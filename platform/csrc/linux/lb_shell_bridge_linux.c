#include "lb_platform.h"
#include "lb_json_min.h"

#include <ctype.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static bool lb_file_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0;
}

static bool lb_dir_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

// Reads a command's stdout without a shell. Returns malloc'd buffer + length.
static uint8_t *lb_exec_capture_bytes(char *const argv[], size_t *out_len, int *out_exit) {
    if (out_len) *out_len = 0;
    int pipefd[2];
    if (pipe(pipefd) != 0) return NULL;
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return NULL;
    }
    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        int dn = open("/dev/null", O_WRONLY);
        if (dn >= 0) { dup2(dn, STDERR_FILENO); close(dn); }
        execvp(argv[0], argv);
        _exit(127);
    }
    close(pipefd[1]);
    LbBuf b;
    lb_buf_init(&b);
    char chunk[4096];
    ssize_t n;
    while ((n = read(pipefd[0], chunk, sizeof(chunk))) > 0) {
        lb_buf_push_mem(&b, chunk, (size_t)n);
        if (b.len > 32 * 1024 * 1024) break;
    }
    close(pipefd[0]);
    int st = 0;
    waitpid(pid, &st, 0);
    if (out_exit) *out_exit = WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    if (out_len) *out_len = b.len;
    return (uint8_t *)b.data;
}

int32_t lb_read_legacy_user_defaults(uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) return -1;
    LbBuf b;
    lb_buf_init(&b);
    lb_buf_push_str(&b, "{}");
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

int32_t lb_statusbar_set(int32_t visible, const uint8_t *state_json, size_t len, int32_t wake_fd) {
    (void)visible; (void)state_json; (void)len; (void)wake_fd;
    return 0;
}

int32_t lb_statusbar_pop_action(void) {
    return 0;
}

void lb_app_activate(void) {
}

// Checks Omarchy theme mode (`~/.config/omarchy/current/theme/colors.toml` or `light.mode`),
// then Freedesktop/GNOME `color-scheme`, then `GTK_THEME`. Defaults to dark on Omarchy/Hyprland.
int32_t lb_system_is_dark_mode(void) {
    const char *home = getenv("HOME");
    if (home && home[0] != '\0') {
        char theme_dir[512];
        snprintf(theme_dir, sizeof(theme_dir), "%s/.config/omarchy/current/theme", home);
        if (lb_dir_exists(theme_dir)) {
            char light_marker[540];
            snprintf(light_marker, sizeof(light_marker), "%s/light.mode", theme_dir);
            if (lb_file_exists(light_marker)) {
                return 0;
            }
            char colors_toml[540];
            snprintf(colors_toml, sizeof(colors_toml), "%s/colors.toml", theme_dir);
            FILE *f = fopen(colors_toml, "r");
            if (f) {
                char line[256];
                while (fgets(line, sizeof(line), f)) {
                    const char *p = line;
                    while (*p == ' ' || *p == '\t') p++;
                    if (strncmp(p, "mode", 4) == 0) {
                        const char *eq = strchr(p + 4, '=');
                        if (eq) {
                            if (strstr(eq, "light") != NULL) {
                                fclose(f);
                                return 0;
                            }
                            if (strstr(eq, "dark") != NULL) {
                                fclose(f);
                                return 1;
                            }
                        }
                    }
                }
                fclose(f);
            }
            // Omarchy defaults to dark mode when neither light.mode nor mode = "light" is set.
            return 1;
        }
    }

    // Standard Freedesktop / GNOME color-scheme check via gsettings
    char *g_argv[] = { "gsettings", "get", "org.gnome.desktop.interface", "color-scheme", NULL };
    size_t glen = 0;
    int grc = -1;
    uint8_t *gout = lb_exec_capture_bytes(g_argv, &glen, &grc);
    if (gout && grc == 0 && glen > 0) {
        if (strstr((const char *)gout, "prefer-dark") != NULL) {
            free(gout);
            return 1;
        }
        if (strstr((const char *)gout, "prefer-light") != NULL) {
            free(gout);
            return 0;
        }
    }
    free(gout);

    const char *gtk_theme = getenv("GTK_THEME");
    if (gtk_theme && gtk_theme[0] != '\0') {
        if (strstr(gtk_theme, ":dark") != NULL || strstr(gtk_theme, "Dark") != NULL || strstr(gtk_theme, "dark") != NULL) {
            return 1;
        }
        if (strstr(gtk_theme, ":light") != NULL || strstr(gtk_theme, "Light") != NULL) {
            return 0;
        }
    }

    // Default to dark on modern Linux Wayland desktops
    return 1;
}

// --- Live Omarchy / Desktop appearance watcher using inotify ---

static pthread_mutex_t g_app_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_t g_app_thread;
static bool g_app_running = false;
static bool g_app_stop = false;
static int32_t g_app_wake_fd = -1;

static void *lb_appearance_watcher(void *arg) {
    (void)arg;
    int inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    const char *home = getenv("HOME");
    if (inotify_fd >= 0 && home && home[0] != '\0') {
        char omarchy_cur[512];
        snprintf(omarchy_cur, sizeof(omarchy_cur), "%s/.config/omarchy/current", home);
        if (lb_dir_exists(omarchy_cur)) {
            (void)inotify_add_watch(inotify_fd, omarchy_cur, IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MODIFY | IN_ATTRIB);
        }
        char omarchy_theme[540];
        snprintf(omarchy_theme, sizeof(omarchy_theme), "%s/.config/omarchy/current/theme", home);
        if (lb_dir_exists(omarchy_theme)) {
            (void)inotify_add_watch(inotify_fd, omarchy_theme, IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MODIFY);
        }
    }

    int32_t last_dark = lb_system_is_dark_mode();
    while (true) {
        pthread_mutex_lock(&g_app_mu);
        bool stop = g_app_stop;
        int32_t wfd = g_app_wake_fd;
        pthread_mutex_unlock(&g_app_mu);
        if (stop) break;

        if (inotify_fd >= 0) {
            fd_set fds;
            FD_ZERO(&fds);
            FD_SET(inotify_fd, &fds);
            struct timeval tv = { 1, 0 }; // 1s fallback poll
            int r = select(inotify_fd + 1, &fds, NULL, NULL, &tv);
            if (r > 0) {
                char evbuf[1024];
                while (read(inotify_fd, evbuf, sizeof(evbuf)) > 0) {}
            }
        } else {
            struct timespec ts = { 1, 0 };
            nanosleep(&ts, NULL);
        }

        int32_t cur_dark = lb_system_is_dark_mode();
        if (cur_dark != last_dark) {
            last_dark = cur_dark;
            if (wfd >= 0) {
                uint8_t b = 1;
                ssize_t ignored = write(wfd, &b, 1);
                (void)ignored;
            }
        }
    }

    if (inotify_fd >= 0) close(inotify_fd);
    return NULL;
}

void lb_appearance_start_observing(int32_t wake_fd) {
    pthread_mutex_lock(&g_app_mu);
    g_app_wake_fd = wake_fd;
    if (!g_app_running && wake_fd >= 0) {
        g_app_stop = false;
        if (pthread_create(&g_app_thread, NULL, lb_appearance_watcher, NULL) == 0) {
            g_app_running = true;
        }
    }
    pthread_mutex_unlock(&g_app_mu);
}

void lb_appearance_stop_observing(void) {
    pthread_t th;
    bool join = false;
    pthread_mutex_lock(&g_app_mu);
    g_app_wake_fd = -1;
    if (g_app_running) {
        g_app_stop = true;
        g_app_running = false;
        th = g_app_thread;
        join = true;
    }
    pthread_mutex_unlock(&g_app_mu);
    if (join) {
        pthread_join(th, NULL);
    }
}

// --- Linux Desktop Helpers (File Dialog, URL Open, Wayland/X11 Clipboard PNG) ---

int32_t lb_desktop_open_files(
    const uint8_t *title,
    size_t title_len,
    const uint8_t *exts_csv,
    size_t exts_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    (void)exts_csv; (void)exts_len;
    if (!out_meta || meta_len < 2) return -1;

    char title_buf[128] = "Choose Card Image";
    if (title && title_len > 0) {
        size_t n = title_len < sizeof(title_buf) - 1 ? title_len : sizeof(title_buf) - 1;
        memcpy(title_buf, title, n);
        title_buf[n] = '\0';
    }

    size_t olen = 0;
    int rc = -1;
    char *z_argv[] = {
        "zenity", "--file-selection",
        "--title", title_buf,
        "--file-filter=Images | *.png *.jpg *.jpeg *.webp *.bmp *.gif *.tif *.tiff",
        NULL
    };
    uint8_t *out = lb_exec_capture_bytes(z_argv, &olen, &rc);

    if (rc == 127) {
        free(out);
        char *k_argv[] = {
            "kdialog", "--getopenfilename", ".",
            "*.png *.jpg *.jpeg *.webp|Image Files",
            "--title", title_buf,
            NULL
        };
        out = lb_exec_capture_bytes(k_argv, &olen, &rc);
    }
    if (rc == 127) {
        free(out);
        char *y_argv[] = { "yad", "--file", "--title", title_buf, NULL };
        out = lb_exec_capture_bytes(y_argv, &olen, &rc);
    }

    if (!out || rc != 0 || olen == 0) {
        free(out);
        return -1;
    }

    // Trim trailing newline(s)
    while (olen > 0 && (out[olen - 1] == '\n' || out[olen - 1] == '\r')) {
        out[--olen] = '\0';
    }
    if (olen == 0) {
        free(out);
        return -1;
    }

    LbBuf res;
    lb_buf_init(&res);
    lb_buf_push_ch(&res, '[');
    lb_buf_push_json_str(&res, (const char *)out);
    lb_buf_push_ch(&res, ']');
    free(out);
    return lb_buf_finish_meta(&res, out_meta, meta_len);
}

int32_t lb_desktop_open_url(const uint8_t *url, size_t url_len) {
    if (!url || url_len == 0 || url_len > 4096) return -1;
    char *u = (char *)malloc(url_len + 1);
    if (!u) return -1;
    memcpy(u, url, url_len);
    u[url_len] = '\0';
    if (strncmp(u, "https://", 8) != 0 && strncmp(u, "http://", 7) != 0) {
        free(u);
        return -1;
    }
    pid_t pid = fork();
    if (pid == 0) {
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) { dup2(dn, 0); dup2(dn, 1); dup2(dn, 2); close(dn); }
        char *argv[] = { "xdg-open", u, NULL };
        execvp(argv[0], argv);
        _exit(127);
    }
    free(u);
    return pid > 0 ? 0 : -1;
}

int32_t lb_desktop_clipboard_read_png(uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) return -1;
    size_t len = 0;
    int rc = -1;
    char *wl_argv[] = { "wl-paste", "--no-newline", "--type", "image/png", NULL };
    uint8_t *data = lb_exec_capture_bytes(wl_argv, &len, &rc);
    if (rc != 0 || len < 8) {
        free(data);
        char *xc_argv[] = { "xclip", "-selection", "clipboard", "-t", "image/png", "-o", NULL };
        data = lb_exec_capture_bytes(xc_argv, &len, &rc);
    }
    if (!data || rc != 0 || len < 8) {
        free(data);
        return -1;
    }
    // Verify PNG magic signature
    static const uint8_t png_sig[8] = { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' };
    if (memcmp(data, png_sig, 8) != 0) {
        free(data);
        return -1;
    }
    out_meta[0] = (uint64_t)(uintptr_t)data;
    out_meta[1] = (uint64_t)len;
    return 0;
}
