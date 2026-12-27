#include "lb_platform.h"
#include "lb_json_min.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static char *lb_copy_cstr(const uint8_t *p, size_t len) {
    char *s = (char *)malloc(len + 1);
    if (!s) return NULL;
    if (len > 0 && p) memcpy(s, p, len);
    s[len] = '\0';
    return s;
}

static bool lb_is_executable(const char *path) {
    return path && access(path, X_OK) == 0;
}

static bool lb_find_in_path(const char *name, char *out_path, size_t out_sz) {
    if (!name || !out_path || out_sz == 0) return false;
    const char *path_env = getenv("PATH");
    if (!path_env) path_env = "/usr/local/bin:/usr/bin:/bin";
    const char *p = path_env;
    while (*p) {
        const char *colon = strchr(p, ':');
        size_t dlen = colon ? (size_t)(colon - p) : strlen(p);
        if (dlen > 0 && dlen + 1 + strlen(name) + 1 < out_sz) {
            memcpy(out_path, p, dlen);
            out_path[dlen] = '/';
            strcpy(out_path + dlen + 1, name);
            if (access(out_path, X_OK) == 0) return true;
        }
        if (!colon) break;
        p = colon + 1;
    }
    return false;
}

static int lb_exec_capture_both(char *const argv[], LbBuf *out_stdout, LbBuf *out_stderr) {
    int out_pipe[2] = { -1, -1 };
    int err_pipe[2] = { -1, -1 };
    if (pipe(out_pipe) != 0) return -1;
    if (pipe(err_pipe) != 0) {
        close(out_pipe[0]); close(out_pipe[1]);
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(out_pipe[0]); close(out_pipe[1]);
        close(err_pipe[0]); close(err_pipe[1]);
        return -1;
    }
    if (pid == 0) {
        close(out_pipe[0]);
        close(err_pipe[0]);
        dup2(out_pipe[1], STDOUT_FILENO);
        dup2(err_pipe[1], STDERR_FILENO);
        close(out_pipe[1]);
        close(err_pipe[1]);
        int dn = open("/dev/null", O_RDONLY);
        if (dn >= 0) { dup2(dn, STDIN_FILENO); close(dn); }
        execv(argv[0], argv);
        _exit(127);
    }

    close(out_pipe[1]);
    close(err_pipe[1]);

    // Read both pipes using select to prevent deadlocks on large output
    int flags_o = fcntl(out_pipe[0], F_GETFL, 0);
    int flags_e = fcntl(err_pipe[0], F_GETFL, 0);
    fcntl(out_pipe[0], F_SETFL, flags_o | O_NONBLOCK);
    fcntl(err_pipe[0], F_SETFL, flags_e | O_NONBLOCK);

    bool open_o = true;
    bool open_e = true;
    char buf[4096];
    while (open_o || open_e) {
        fd_set rfds;
        FD_ZERO(&rfds);
        int maxfd = -1;
        if (open_o) { FD_SET(out_pipe[0], &rfds); if (out_pipe[0] > maxfd) maxfd = out_pipe[0]; }
        if (open_e) { FD_SET(err_pipe[0], &rfds); if (err_pipe[0] > maxfd) maxfd = err_pipe[0]; }
        int r = select(maxfd + 1, &rfds, NULL, NULL, NULL);
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (open_o && FD_ISSET(out_pipe[0], &rfds)) {
            ssize_t n = read(out_pipe[0], buf, sizeof(buf));
            if (n > 0) {
                if (out_stdout && out_stdout->len < 256 * 1024) lb_buf_push_mem(out_stdout, buf, (size_t)n);
            } else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) {
                open_o = false;
            }
        }
        if (open_e && FD_ISSET(err_pipe[0], &rfds)) {
            ssize_t n = read(err_pipe[0], buf, sizeof(buf));
            if (n > 0) {
                if (out_stderr && out_stderr->len < 256 * 1024) lb_buf_push_mem(out_stderr, buf, (size_t)n);
            } else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) {
                open_e = false;
            }
        }
    }

    close(out_pipe[0]);
    close(err_pipe[0]);

    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static bool lb_spawn_detached_relaunch(const char *target_exe) {
    pid_t old_pid = getpid();
    pid_t pid = fork();
    if (pid < 0) return false;
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 < 0) _exit(1);
        if (pid2 > 0) _exit(0);

        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDOUT_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > 2) close(dn);
        }

        // Wait up to 15 seconds for the previous LoyaltyBase process to exit cleanly
        for (int i = 0; i < 150; i++) {
            if (kill(old_pid, 0) != 0 && errno == ESRCH) {
                break;
            }
            struct timespec ts = { 0, 100 * 1000 * 1000 };
            nanosleep(&ts, NULL);
        }

        char *argv[] = { (char *)target_exe, NULL };
        execv(target_exe, argv);
        _exit(127);
    }
    int st = 0;
    waitpid(pid, &st, 0);
    return true;
}

static int32_t lb_return_install_result(bool ok, bool cancelled, const char *err, uint64_t *out_meta, size_t meta_len) {
    LbBuf b;
    lb_buf_init(&b);
    lb_buf_push_str(&b, "{\"ok\":");
    lb_buf_push_str(&b, ok ? "true" : "false");
    lb_buf_push_str(&b, ",\"cancelled\":");
    lb_buf_push_str(&b, cancelled ? "true" : "false");
    lb_buf_push_str(&b, ",\"error\":");
    lb_buf_push_json_str(&b, err ? err : "");
    lb_buf_push_ch(&b, '}');
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

int32_t lb_update_check_target(uint64_t *out_meta, size_t meta_len) {
    char exe_buf[4096];
    ssize_t n = readlink("/proc/self/exe", exe_buf, sizeof(exe_buf) - 1);
    if (n < 0) n = 0;
    exe_buf[n] = '\0';

    const char *allow_dev = getenv("LOYALTYBASE_ALLOW_DEV_SELF_UPDATE");
    bool force_allow = (allow_dev != NULL && strcmp(allow_dev, "1") == 0);
    bool has_pacman = lb_is_executable("/usr/bin/pacman");
    bool is_packaged = (strcmp(exe_buf, "/usr/bin/loyaltybase") == 0);

    bool can_update = has_pacman && (is_packaged || force_allow);
    const char *reason = "";
    if (!has_pacman) {
        reason = "Automatic package installation requires Arch Linux / Omarchy (pacman).";
    } else if (!is_packaged && !force_allow) {
        reason = "Self-updating is only available in packaged LoyaltyBase installations.";
    }

    LbBuf b;
    lb_buf_init(&b);
    lb_buf_push_str(&b, "{\"canSelfUpdate\":");
    lb_buf_push_str(&b, can_update ? "true" : "false");
    lb_buf_push_str(&b, ",\"targetPath\":");
    lb_buf_push_json_str(&b, is_packaged ? "/usr/bin/loyaltybase" : exe_buf);
    lb_buf_push_str(&b, ",\"bundleVersion\":\"\"");
    lb_buf_push_str(&b, ",\"reason\":");
    lb_buf_push_json_str(&b, reason);
    lb_buf_push_ch(&b, '}');
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

int32_t lb_update_prepare_artifact(
    const uint8_t *artifact_path,
    size_t artifact_len,
    const uint8_t *expected_version,
    size_t version_len,
    const uint8_t *stage_dir,
    size_t stage_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    (void)stage_dir;
    (void)stage_len;
    char *pkg_path = lb_copy_cstr(artifact_path, artifact_len);
    char *exp_ver = lb_copy_cstr(expected_version, version_len);
    if (!pkg_path || pkg_path[0] == '\0') {
        free(pkg_path);
        free(exp_ver);
        LbBuf b;
        lb_buf_init(&b);
        lb_buf_push_str(&b, "{\"ok\":false,\"stagedPath\":\"\",\"error\":\"Missing Arch package path.\"}");
        return lb_buf_finish_meta(&b, out_meta, meta_len);
    }

    if (!lb_is_executable("/usr/bin/pacman")) {
        free(pkg_path);
        free(exp_ver);
        LbBuf b;
        lb_buf_init(&b);
        lb_buf_push_str(&b, "{\"ok\":false,\"stagedPath\":\"\",\"error\":\"pacman was not found on this system.\"}");
        return lb_buf_finish_meta(&b, out_meta, meta_len);
    }

    // Verify package metadata unprivileged with `pacman -Qp <pkg>` -> "loyaltybase 2.4.0-1"
    char *argv[] = { "/usr/bin/pacman", "-Qp", pkg_path, NULL };
    LbBuf out_buf, err_buf;
    lb_buf_init(&out_buf);
    lb_buf_init(&err_buf);
    int rc = lb_exec_capture_both(argv, &out_buf, &err_buf);

    bool valid = false;
    const char *err_msg = "Downloaded file is not a valid LoyaltyBase Arch package.";
    if (rc == 0 && out_buf.data && strncmp(out_buf.data, "loyaltybase ", 12) == 0) {
        const char *ver_start = out_buf.data + 12;
        const char *norm_exp = (exp_ver && (exp_ver[0] == 'v' || exp_ver[0] == 'V')) ? (exp_ver + 1) : exp_ver;
        if (!norm_exp || norm_exp[0] == '\0') {
            valid = true;
        } else {
            size_t elen = strlen(norm_exp);
            if (strncmp(ver_start, norm_exp, elen) == 0 &&
                (ver_start[elen] == '-' || ver_start[elen] == '\n' || ver_start[elen] == '\r' || ver_start[elen] == '\0')) {
                valid = true;
            } else {
                err_msg = "Downloaded Arch package version does not match the expected release.";
            }
        }
    } else if (err_buf.data && err_buf.len > 0) {
        err_msg = err_buf.data;
    }

    LbBuf res;
    lb_buf_init(&res);
    lb_buf_push_str(&res, "{\"ok\":");
    lb_buf_push_str(&res, valid ? "true" : "false");
    lb_buf_push_str(&res, ",\"stagedPath\":");
    lb_buf_push_json_str(&res, valid ? pkg_path : "");
    lb_buf_push_str(&res, ",\"error\":");
    lb_buf_push_json_str(&res, valid ? "" : err_msg);
    lb_buf_push_ch(&res, '}');

    free(out_buf.data);
    free(err_buf.data);
    free(pkg_path);
    free(exp_ver);
    return lb_buf_finish_meta(&res, out_meta, meta_len);
}

static int lb_run_terminal_sudo_pacman(const char *pkg_path) {
    char rc_path[128];
    snprintf(rc_path, sizeof(rc_path), "/tmp/lb-upd-rc-%d.txt", (int)getpid());
    unlink(rc_path);

    const char *sh_cmd =
        "echo 'Installing LoyaltyBase update via pacman...'; "
        "sudo /usr/bin/pacman -U \"$1\"; "
        "rc=$?; printf '%d' \"$rc\" > \"$2\"; "
        "if [ \"$rc\" -ne 0 ]; then echo ''; echo 'Update failed. Press Enter to close...'; read _; fi; "
        "exit \"$rc\"";

    char term_path[512];
    char *argv[16];
    int idx = 0;

    if (lb_find_in_path("xdg-terminal-exec", term_path, sizeof(term_path))) {
        argv[idx++] = term_path;
        argv[idx++] = "/bin/sh";
        argv[idx++] = "-c";
        argv[idx++] = (char *)sh_cmd;
        argv[idx++] = "lb-update";
        argv[idx++] = (char *)pkg_path;
        argv[idx++] = rc_path;
        argv[idx] = NULL;
    } else if (lb_find_in_path("ghostty", term_path, sizeof(term_path)) ||
               lb_find_in_path("alacritty", term_path, sizeof(term_path))) {
        argv[idx++] = term_path;
        argv[idx++] = "-e";
        argv[idx++] = "/bin/sh";
        argv[idx++] = "-c";
        argv[idx++] = (char *)sh_cmd;
        argv[idx++] = "lb-update";
        argv[idx++] = (char *)pkg_path;
        argv[idx++] = rc_path;
        argv[idx] = NULL;
    } else if (lb_find_in_path("kitty", term_path, sizeof(term_path)) ||
               lb_find_in_path("foot", term_path, sizeof(term_path))) {
        argv[idx++] = term_path;
        argv[idx++] = "/bin/sh";
        argv[idx++] = "-c";
        argv[idx++] = (char *)sh_cmd;
        argv[idx++] = "lb-update";
        argv[idx++] = (char *)pkg_path;
        argv[idx++] = rc_path;
        argv[idx] = NULL;
    } else if (lb_find_in_path("wezterm", term_path, sizeof(term_path))) {
        argv[idx++] = term_path;
        argv[idx++] = "start";
        argv[idx++] = "--";
        argv[idx++] = "/bin/sh";
        argv[idx++] = "-c";
        argv[idx++] = (char *)sh_cmd;
        argv[idx++] = "lb-update";
        argv[idx++] = (char *)pkg_path;
        argv[idx++] = rc_path;
        argv[idx] = NULL;
    } else {
        return -2; // No supported terminal emulator found
    }

    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        execv(argv[0], argv);
        _exit(127);
    }
    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}

    FILE *f = fopen(rc_path, "r");
    if (!f) {
        // Terminal was closed before command finished
        return 126;
    }
    int pkg_rc = -1;
    if (fscanf(f, "%d", &pkg_rc) != 1) pkg_rc = -1;
    fclose(f);
    unlink(rc_path);
    return pkg_rc;
}

int32_t lb_update_install_and_schedule_relaunch(
    const uint8_t *staged_path,
    size_t staged_len,
    const uint8_t *target_path,
    size_t target_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    char *pkg_path = lb_copy_cstr(staged_path, staged_len);
    char *target_exe = lb_copy_cstr(target_path, target_len);
    if (!pkg_path || pkg_path[0] == '\0') {
        free(pkg_path);
        free(target_exe);
        return lb_return_install_result(false, false, "Missing downloaded Arch package path.", out_meta, meta_len);
    }

    struct stat lock_st;
    if (stat("/var/lib/pacman/db.lck", &lock_st) == 0) {
        free(pkg_path);
        free(target_exe);
        return lb_return_install_result(
            false,
            false,
            "Another package manager operation is running (/var/lib/pacman/db.lck). Wait for it to finish and retry.",
            out_meta,
            meta_len
        );
    }

    bool installed = false;
    bool cancelled = false;
    bool try_terminal_fallback = false;
    char err_msg[512] = "Package installation failed.";

    if (lb_is_executable("/usr/bin/pkexec")) {
        char *pk_argv[] = { "/usr/bin/pkexec", "/usr/bin/pacman", "-U", "--noconfirm", pkg_path, NULL };
        LbBuf out_b, err_b;
        lb_buf_init(&out_b);
        lb_buf_init(&err_b);
        int rc = lb_exec_capture_both(pk_argv, &out_b, &err_b);
        if (rc == 0) {
            installed = true;
        } else if (rc == 126 || rc == 127) {
            const char *es = err_b.data ? err_b.data : "";
            if (strstr(es, "No authentication agent") != NULL ||
                strstr(es, "authentication agent") != NULL ||
                rc == 127) {
                try_terminal_fallback = true;
            } else {
                cancelled = true;
                snprintf(err_msg, sizeof(err_msg), "Administrator authentication was cancelled.");
            }
        } else {
            if (err_b.data && err_b.len > 0) {
                snprintf(err_msg, sizeof(err_msg), "%.480s", err_b.data);
            } else if (out_b.data && out_b.len > 0) {
                snprintf(err_msg, sizeof(err_msg), "%.480s", out_b.data);
            }
        }
        free(out_b.data);
        free(err_b.data);
    } else {
        try_terminal_fallback = true;
    }

    if (!installed && try_terminal_fallback) {
        int trc = lb_run_terminal_sudo_pacman(pkg_path);
        if (trc == 0) {
            installed = true;
        } else if (trc == 126) {
            cancelled = true;
            snprintf(err_msg, sizeof(err_msg), "Administrator authentication was cancelled.");
        } else if (trc == -2) {
            snprintf(err_msg, sizeof(err_msg), "Neither a Polkit authentication agent nor a supported terminal was found. Run: sudo pacman -U %s", pkg_path);
        } else {
            snprintf(err_msg, sizeof(err_msg), "pacman failed to install the update (exit code %d).", trc);
        }
    }

    if (!installed) {
        free(pkg_path);
        free(target_exe);
        return lb_return_install_result(false, cancelled, err_msg, out_meta, meta_len);
    }

    const char *relaunch_bin = (target_exe && target_exe[0] != '\0') ? target_exe : "/usr/bin/loyaltybase";
    bool ok = lb_spawn_detached_relaunch(relaunch_bin);
    free(pkg_path);
    free(target_exe);
    if (!ok) {
        return lb_return_install_result(false, false, "Update installed, but LoyaltyBase could not schedule automatic relaunch.", out_meta, meta_len);
    }
    return lb_return_install_result(true, false, "", out_meta, meta_len);
}
