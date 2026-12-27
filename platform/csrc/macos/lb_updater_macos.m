#import "lb_platform.h"

#import <Foundation/Foundation.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

static int32_t lb_upd_return_json(id obj, uint64_t *out_meta, size_t meta_len) {
    if (!obj || !out_meta || meta_len < 2) return -1;
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:&err];
    if (!data || err) return -1;
    size_t n = data.length;
    uint8_t *buf = (uint8_t *)malloc(n > 0 ? n : 1);
    if (!buf) return -1;
    if (n > 0) memcpy(buf, data.bytes, n);
    out_meta[0] = (uint64_t)(uintptr_t)buf;
    out_meta[1] = (uint64_t)n;
    return 0;
}

static NSString *lb_upd_str(const uint8_t *ptr, size_t len) {
    if (!ptr || len == 0) return @"";
    return [[NSString alloc] initWithBytes:ptr length:len encoding:NSUTF8StringEncoding] ?: @"";
}

static int lb_run_task(NSString *launchPath, NSArray<NSString *> *args, NSString **outStdout, NSString **outStderr) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:launchPath];
    task.arguments = args;

    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = errPipe;

    NSError *launchErr = nil;
    if (![task launchAndReturnError:&launchErr]) {
        if (outStderr) *outStderr = launchErr.localizedDescription ?: @"Failed to launch helper tool.";
        return -1;
    }

    NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
    NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];

    if (outStdout) {
        *outStdout = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
    }
    if (outStderr) {
        *outStderr = [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"";
    }
    return (int)task.terminationStatus;
}

static NSString *lb_codesign_team_identifier(NSString *bundlePath) {
    NSString *outText = nil;
    NSString *errText = nil;
    int rc = lb_run_task(@"/usr/bin/codesign", @[ @"-dv", bundlePath ], &outText, &errText);
    if (rc != 0) return @"";
    NSString *combined = [NSString stringWithFormat:@"%@\n%@", outText ?: @"", errText ?: @""];
    for (NSString *line in [combined componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if ([line hasPrefix:@"TeamIdentifier="]) {
            NSString *val = [[line substringFromIndex:[@"TeamIdentifier=" length]]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([val isEqualToString:@"not set"]) return @"";
            return val;
        }
    }
    return @"";
}

static NSString *lb_normalize_version_str(NSString *raw) {
    NSString *t = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([t hasPrefix:@"v"] || [t hasPrefix:@"V"]) {
        t = [t substringFromIndex:1];
    }
    return t;
}

static NSString *lb_sh_single_quote(NSString *s) {
    NSString *escaped = [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    return [NSString stringWithFormat:@"'%@'", escaped];
}

static NSString *lb_applescript_quote(NSString *s) {
    NSString *a = [s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    NSString *b = [a stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    return [NSString stringWithFormat:@"\"%@\"", b];
}

int32_t lb_update_check_target(uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        NSString *bundlePath = bundle.bundlePath ?: @"";
        NSString *ver = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";

        const char *allowDev = getenv("LOYALTYBASE_ALLOW_DEV_SELF_UPDATE");
        BOOL forceAllow = (allowDev != NULL && strcmp(allowDev, "1") == 0);

        if (![bundlePath hasSuffix:@".app"]) {
            if (forceAllow) {
                return lb_upd_return_json(@{
                    @"canSelfUpdate": @YES,
                    @"targetPath": bundlePath,
                    @"bundleVersion": ver,
                    @"reason": @""
                }, out_meta, meta_len);
            }
            return lb_upd_return_json(@{
                @"canSelfUpdate": @NO,
                @"targetPath": bundlePath,
                @"bundleVersion": ver,
                @"reason": @"Self-updating is only available in packaged LoyaltyBase installations."
            }, out_meta, meta_len);
        }

        if ([bundlePath hasPrefix:@"/Volumes/"] || [bundlePath containsString:@"/AppTranslocation/"]) {
            return lb_upd_return_json(@{
                @"canSelfUpdate": @NO,
                @"targetPath": bundlePath,
                @"bundleVersion": ver,
                @"reason": @"Move LoyaltyBase.app to your Applications folder to enable self-updating."
            }, out_meta, meta_len);
        }

        return lb_upd_return_json(@{
            @"canSelfUpdate": @YES,
            @"targetPath": bundlePath,
            @"bundleVersion": ver,
            @"reason": @""
        }, out_meta, meta_len);
    }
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
    @autoreleasepool {
        NSString *dmgPath = lb_upd_str(artifact_path, artifact_len);
        NSString *expVer = lb_normalize_version_str(lb_upd_str(expected_version, version_len));
        NSString *stageRoot = lb_upd_str(stage_dir, stage_len);
        if (dmgPath.length == 0 || stageRoot.length == 0) {
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": @"Invalid update staging paths."
            }, out_meta, meta_len);
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *fsErr = nil;
        [fm removeItemAtPath:stageRoot error:nil];
        NSString *mntDir = [stageRoot stringByAppendingPathComponent:@"mnt"];
        if (![fm createDirectoryAtPath:mntDir withIntermediateDirectories:YES attributes:nil error:&fsErr]) {
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": fsErr.localizedDescription ?: @"Could not create staging directory."
            }, out_meta, meta_len);
        }

        NSString *attachOut = nil;
        NSString *attachErr = nil;
        int attachRc = lb_run_task(
            @"/usr/bin/hdiutil",
            @[ @"attach", @"-nobrowse", @"-readonly", @"-noautoopen", @"-mountpoint", mntDir, dmgPath ],
            &attachOut,
            &attachErr
        );
        if (attachRc != 0) {
            [fm removeItemAtPath:stageRoot error:nil];
            NSString *msg = attachErr.length > 0 ? attachErr : @"Could not mount downloaded disk image.";
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": [msg stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            }, out_meta, meta_len);
        }

        NSString *stagedApp = [stageRoot stringByAppendingPathComponent:@"LoyaltyBase.app"];
        NSString *copyError = nil;
        @try {
            NSString *srcApp = [mntDir stringByAppendingPathComponent:@"LoyaltyBase.app"];
            if (![fm fileExistsAtPath:srcApp]) {
                NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:mntDir error:nil] ?: @[];
                for (NSString *entry in entries) {
                    if ([entry hasSuffix:@".app"]) {
                        srcApp = [mntDir stringByAppendingPathComponent:entry];
                        break;
                    }
                }
            }
            if (![fm fileExistsAtPath:srcApp]) {
                copyError = @"Downloaded disk image does not contain LoyaltyBase.app.";
            } else {
                NSString *dittoOut = nil;
                NSString *dittoErr = nil;
                int dittoRc = lb_run_task(@"/usr/bin/ditto", @[ srcApp, stagedApp ], &dittoOut, &dittoErr);
                if (dittoRc != 0) {
                    copyError = dittoErr.length > 0 ? dittoErr : @"Failed to extract LoyaltyBase.app from disk image.";
                }
            }
        } @finally {
            NSString *detOut = nil;
            NSString *detErr = nil;
            (void)lb_run_task(@"/usr/bin/hdiutil", @[ @"detach", mntDir, @"-force" ], &detOut, &detErr);
            [fm removeItemAtPath:mntDir error:nil];
        }

        if (copyError != nil) {
            [fm removeItemAtPath:stageRoot error:nil];
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": [copyError stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            }, out_meta, meta_len);
        }

        // Verify staged Info.plist bundle identifier and version
        NSString *plistPath = [stagedApp stringByAppendingPathComponent:@"Contents/Info.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
        NSString *bundleId = [info[@"CFBundleIdentifier"] isKindOfClass:[NSString class]] ? info[@"CFBundleIdentifier"] : @"";
        NSString *stagedVer = [info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]] ? lb_normalize_version_str(info[@"CFBundleShortVersionString"]) : @"";
        if (![bundleId isEqualToString:@"app.loyaltybase.LoyaltyBase"]) {
            [fm removeItemAtPath:stageRoot error:nil];
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": @"Downloaded app bundle identifier does not match LoyaltyBase."
            }, out_meta, meta_len);
        }
        if (expVer.length > 0 && stagedVer.length > 0 && ![stagedVer isEqualToString:expVer]) {
            [fm removeItemAtPath:stageRoot error:nil];
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": [NSString stringWithFormat:@"Downloaded app version (%@) does not match expected release (%@).", stagedVer, expVer]
            }, out_meta, meta_len);
        }

        // Clear quarantine flag on verified staged bundle before signature verification/launch
        NSString *xOut = nil;
        NSString *xErr = nil;
        (void)lb_run_task(@"/usr/bin/xattr", @[ @"-dr", @"com.apple.quarantine", stagedApp ], &xOut, &xErr);

        // Verify code signature integrity
        NSString *csOut = nil;
        NSString *csErr = nil;
        int csRc = lb_run_task(@"/usr/bin/codesign", @[ @"--verify", @"--deep", @"--strict", stagedApp ], &csOut, &csErr);
        if (csRc != 0) {
            [fm removeItemAtPath:stageRoot error:nil];
            NSString *detail = csErr.length > 0 ? csErr : @"Code signature verification failed for staged LoyaltyBase.app.";
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"stagedPath": @"",
                @"error": [detail stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            }, out_meta, meta_len);
        }

        // Enforce TeamIdentifier continuity when the running bundle is signed by a real Apple team
        NSString *runningBundle = [NSBundle mainBundle].bundlePath ?: @"";
        if ([runningBundle hasSuffix:@".app"]) {
            NSString *curTeam = lb_codesign_team_identifier(runningBundle);
            if (curTeam.length > 0) {
                NSString *newTeam = lb_codesign_team_identifier(stagedApp);
                if (![curTeam isEqualToString:newTeam]) {
                    [fm removeItemAtPath:stageRoot error:nil];
                    return lb_upd_return_json(@{
                        @"ok": @NO,
                        @"stagedPath": @"",
                        @"error": @"Downloaded app signing team does not match the installed LoyaltyBase app."
                    }, out_meta, meta_len);
                }
            }
        }

        return lb_upd_return_json(@{
            @"ok": @YES,
            @"stagedPath": stagedApp,
            @"error": @""
        }, out_meta, meta_len);
    }
}

static BOOL lb_spawn_detached_shell(const char *script, const char *arg1, const char *arg2, const char *arg3, const char *arg4) {
    pid_t pid = fork();
    if (pid < 0) return NO;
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
        execl("/bin/sh", "sh", "-c", script, "lb-updater", arg1, arg2, arg3, arg4, (char *)NULL);
        _exit(127);
    }
    int status = 0;
    waitpid(pid, &status, 0);
    return YES;
}

int32_t lb_update_install_and_schedule_relaunch(
    const uint8_t *staged_path,
    size_t staged_len,
    const uint8_t *target_path,
    size_t target_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    @autoreleasepool {
        NSString *stagedApp = lb_upd_str(staged_path, staged_len);
        NSString *targetApp = lb_upd_str(target_path, target_len);
        if (stagedApp.length == 0 || targetApp.length == 0) {
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"cancelled": @NO,
                @"error": @"Missing update bundle path."
            }, out_meta, meta_len);
        }

        NSString *parentDir = [targetApp stringByDeletingLastPathComponent];
        NSString *stageParent = [stagedApp stringByDeletingLastPathComponent];
        char pidBuf[32];
        snprintf(pidBuf, sizeof(pidBuf), "%d", (int)getpid());

        BOOL userWritable = (access(parentDir.fileSystemRepresentation, W_OK) == 0) &&
                            (access(targetApp.fileSystemRepresentation, W_OK) == 0);

        if (!userWritable) {
            // Prompt for administrator privileges BEFORE quitting so cancelling keeps the app open cleanly.
            NSString *backupPath = [NSString stringWithFormat:@"%@.old-%s", targetApp, pidBuf];
            NSString *shellCmd = [NSString stringWithFormat:
                @"mv %@ %@ && (mv %@ %@ || (mv %@ %@; exit 1)) && rm -rf %@ %@",
                lb_sh_single_quote(targetApp),
                lb_sh_single_quote(backupPath),
                lb_sh_single_quote(stagedApp),
                lb_sh_single_quote(targetApp),
                lb_sh_single_quote(backupPath),
                lb_sh_single_quote(targetApp),
                lb_sh_single_quote(backupPath),
                lb_sh_single_quote(stageParent)
            ];
            NSString *appleScript = [NSString stringWithFormat:@"do shell script %@ with administrator privileges", lb_applescript_quote(shellCmd)];
            NSString *asOut = nil;
            NSString *asErr = nil;
            int asRc = lb_run_task(@"/usr/bin/osascript", @[ @"-e", appleScript ], &asOut, &asErr);
            if (asRc != 0) {
                BOOL cancelled = [asErr containsString:@"-128"] || [asErr.lowercaseString containsString:@"cancel"];
                return lb_upd_return_json(@{
                    @"ok": @NO,
                    @"cancelled": @(cancelled),
                    @"error": cancelled ? @"Administrator authentication was cancelled." : (asErr.length > 0 ? asErr : @"Could not replace LoyaltyBase.app.")
                }, out_meta, meta_len);
            }

            static const char *kRelaunchOnly =
                "i=0; while kill -0 \"$3\" 2>/dev/null && [ $i -lt 150 ]; do sleep 0.1; i=$((i+1)); done; "
                "/usr/bin/open -n \"$1\"";
            if (!lb_spawn_detached_shell(kRelaunchOnly, targetApp.fileSystemRepresentation, "", pidBuf, "")) {
                return lb_upd_return_json(@{
                    @"ok": @NO,
                    @"cancelled": @NO,
                    @"error": @"Update installed, but automatic relaunch could not be scheduled."
                }, out_meta, meta_len);
            }
            return lb_upd_return_json(@{ @"ok": @YES, @"cancelled": @NO, @"error": @"" }, out_meta, meta_len);
        }

        // Standard user-writable bundle swap after clean exit
        static const char *kSwapAndRelaunch =
            "TARGET=\"$1\"; STAGED=\"$2\"; OLDPID=\"$3\"; STAGEDIR=\"$4\"; "
            "i=0; while kill -0 \"$OLDPID\" 2>/dev/null && [ $i -lt 150 ]; do sleep 0.1; i=$((i+1)); done; "
            "BACKUP=\"${TARGET}.old-${OLDPID}\"; "
            "if [ -e \"$TARGET\" ]; then mv \"$TARGET\" \"$BACKUP\" || exit 1; fi; "
            "if mv \"$STAGED\" \"$TARGET\"; then "
            "  rm -rf \"$BACKUP\" \"$STAGEDIR\"; "
            "  /usr/bin/open -n \"$TARGET\"; "
            "else "
            "  if [ -e \"$BACKUP\" ]; then mv \"$BACKUP\" \"$TARGET\"; fi; "
            "  exit 1; "
            "fi";

        if (!lb_spawn_detached_shell(
                kSwapAndRelaunch,
                targetApp.fileSystemRepresentation,
                stagedApp.fileSystemRepresentation,
                pidBuf,
                stageParent.fileSystemRepresentation)) {
            return lb_upd_return_json(@{
                @"ok": @NO,
                @"cancelled": @NO,
                @"error": @"Could not schedule bundle replacement helper."
            }, out_meta, meta_len);
        }

        return lb_upd_return_json(@{ @"ok": @YES, @"cancelled": @NO, @"error": @"" }, out_meta, meta_len);
    }
}
