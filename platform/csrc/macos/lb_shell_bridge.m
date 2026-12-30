#import "lb_platform.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

static int32_t lb_shell_return_json(id obj, uint64_t *out_meta, size_t meta_len) {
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

int32_t lb_read_legacy_user_defaults(uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        NSString *tpl = [ud stringForKey:@"selectedPrintTemplateID"];
        if (tpl) dict[@"selectedPrintTemplateID"] = tpl;
        NSString *cam = [ud stringForKey:@"cameraScannerDeviceID"];
        if (cam) dict[@"cameraScannerDeviceID"] = cam;
        NSString *model = [ud stringForKey:@"geminiModel"];
        if (model) dict[@"geminiModel"] = model;
        if ([ud objectForKey:@"remoteAccessEnabled"] != nil) {
            dict[@"remoteAccessEnabled"] = @([ud boolForKey:@"remoteAccessEnabled"]);
        }
        NSString *host = [ud stringForKey:@"remoteAccessHostname"];
        if (host) dict[@"remoteAccessHostname"] = host;
        NSString *ctrl = [ud stringForKey:@"remoteAccessControlURL"];
        if (ctrl) dict[@"remoteAccessControlURL"] = ctrl;
        if ([ud objectForKey:@"showMenuBarExtra"] != nil) {
            dict[@"showMenuBarExtra"] = @([ud boolForKey:@"showMenuBarExtra"]);
        }
        return lb_shell_return_json(dict, out_meta, meta_len);
    }
}

@interface LBStatusBarController : NSObject
@property (nonatomic, strong) NSStatusItem *statusItem;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *actionQueue;
@property (nonatomic, assign) int32_t wakeFd;
@end

@implementation LBStatusBarController

+ (instancetype)shared {
    static LBStatusBarController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[LBStatusBarController alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _actionQueue = [NSMutableArray array];
        _wakeFd = -1;
    }
    return self;
}

- (void)enqueueAction:(int32_t)action {
    @synchronized(self) {
        [self.actionQueue addObject:@(action)];
        if (self.wakeFd >= 0) {
            uint8_t b = 1;
            ssize_t _ = write(self.wakeFd, &b, 1);
            (void)_;
        }
    }
}

- (int32_t)popAction {
    @synchronized(self) {
        if (self.actionQueue.count == 0) return 0;
        int32_t v = [self.actionQueue.firstObject intValue];
        [self.actionQueue removeObjectAtIndex:0];
        return v;
    }
}

- (void)onMenuAction:(NSMenuItem *)sender {
    [self enqueueAction:(int32_t)sender.tag];
}

- (void)installAppMenuItemsWithWakeFd:(int32_t)wakeFd {
    @synchronized(self) {
        if (wakeFd >= 0) {
            self.wakeFd = wakeFd;
        }
    }
    dispatch_block_t blk = ^{
        if (NSApp == nil || NSApp.mainMenu == nil || NSApp.mainMenu.numberOfItems == 0) {
            return;
        }
        NSMenu *appMenu = [NSApp.mainMenu itemAtIndex:0].submenu;
        if (appMenu == nil) {
            return;
        }
        if ([appMenu itemWithTag:10] == nil) {
            NSMenuItem *about = [[NSMenuItem alloc] initWithTitle:@"About LoyaltyBase"
                                                           action:@selector(onMenuAction:)
                                                    keyEquivalent:@""];
            about.target = self;
            about.tag = 10;
            [appMenu insertItem:about atIndex:0];

            NSMenuItem *sep1 = [NSMenuItem separatorItem];
            [appMenu insertItem:sep1 atIndex:1];

            NSMenuItem *settings = [[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                              action:@selector(onMenuAction:)
                                                       keyEquivalent:@","];
            settings.target = self;
            settings.tag = 2;
            [appMenu insertItem:settings atIndex:2];

            NSMenuItem *sep2 = [NSMenuItem separatorItem];
            [appMenu insertItem:sep2 atIndex:3];
        }
    };
    if ([NSThread isMainThread]) {
        blk();
    } else {
        dispatch_async(dispatch_get_main_queue(), blk);
    }
}

- (void)applyVisible:(BOOL)visible state:(NSDictionary *)state wakeFd:(int32_t)wakeFd {
    @synchronized(self) {
        self.wakeFd = wakeFd;
    }
    [self installAppMenuItemsWithWakeFd:wakeFd];
    if (!visible) {
        if (self.statusItem) {
            [[NSStatusBar systemStatusBar] removeStatusItem:self.statusItem];
            self.statusItem = nil;
        }
        return;
    }
    if (!self.statusItem) {
        self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    }

    NSString *symbol = state[@"symbol"] ?: @"creditcard";
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"LoyaltyBase"];
        self.statusItem.button.image = img;
    } else {
        self.statusItem.button.title = @"LB";
    }

    NSMenu *menu = [[NSMenu alloc] init];
    NSString *summary = state[@"summary"] ?: @"LoyaltyBase Server: Stopped";
    NSMenuItem *head = [[NSMenuItem alloc] initWithTitle:summary action:nil keyEquivalent:@""];
    head.enabled = NO;
    [menu addItem:head];

    NSString *endpoint = state[@"endpointUrl"];
    if (endpoint.length > 0) {
        NSMenuItem *ep = [[NSMenuItem alloc] initWithTitle:endpoint action:nil keyEquivalent:@""];
        ep.enabled = NO;
        [menu addItem:ep];
    }

    NSString *clientSummary = state[@"clientSummary"];
    if (clientSummary.length > 0) {
        NSMenuItem *cs = [[NSMenuItem alloc] initWithTitle:clientSummary action:nil keyEquivalent:@""];
        cs.enabled = NO;
        [menu addItem:cs];
    }

    BOOL isRunning = [state[@"isRunning"] boolValue];
    BOOL needsLogin = [state[@"needsLogin"] boolValue];
    BOOL httpsDisabled = [state[@"httpsDisabled"] boolValue];
    BOOL isEnabled = [state[@"isEnabled"] boolValue];
    BOOL canServe = [state[@"canServe"] boolValue];
    BOOL clientEnabled = [state[@"clientEnabled"] boolValue];

    if (isRunning) {
        NSMenuItem *pair = [[NSMenuItem alloc] initWithTitle:@"Pair Device…" action:@selector(onMenuAction:) keyEquivalent:@""];
        pair.target = self;
        pair.tag = 3;
        [menu addItem:pair];
    } else if (needsLogin) {
        NSMenuItem *login = [[NSMenuItem alloc] initWithTitle:@"Open Tailscale Sign-In…" action:@selector(onMenuAction:) keyEquivalent:@""];
        login.target = self;
        login.tag = 5;
        [menu addItem:login];
    } else if (httpsDisabled) {
        NSMenuItem *dns = [[NSMenuItem alloc] initWithTitle:@"Open Tailscale DNS Settings…" action:@selector(onMenuAction:) keyEquivalent:@""];
        dns.target = self;
        dns.tag = 6;
        [menu addItem:dns];
    }

    if (clientEnabled) {
        NSMenuItem *syncNow = [[NSMenuItem alloc] initWithTitle:@"Sync Now" action:@selector(onMenuAction:) keyEquivalent:@""];
        syncNow.target = self;
        syncNow.tag = 9;
        [menu addItem:syncNow];
    }

    NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:@"Serve over Tailscale" action:@selector(onMenuAction:) keyEquivalent:@""];
    toggle.target = self;
    toggle.tag = 4;
    toggle.state = isEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    toggle.enabled = canServe;
    [menu addItem:toggle];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *openMain = [[NSMenuItem alloc] initWithTitle:@"Open LoyaltyBase" action:@selector(onMenuAction:) keyEquivalent:@""];
    openMain.target = self;
    openMain.tag = 1;
    [menu addItem:openMain];

    NSMenuItem *settings = [[NSMenuItem alloc] initWithTitle:@"Settings…" action:@selector(onMenuAction:) keyEquivalent:@","];
    settings.target = self;
    settings.tag = 2;
    [menu addItem:settings];

    NSMenuItem *about = [[NSMenuItem alloc] initWithTitle:@"About LoyaltyBase" action:@selector(onMenuAction:) keyEquivalent:@""];
    about.target = self;
    about.tag = 10;
    [menu addItem:about];

    NSString *updateLabel = state[@"updateLabel"];
    if (updateLabel.length > 0) {
        NSMenuItem *upd = [[NSMenuItem alloc] initWithTitle:updateLabel action:@selector(onMenuAction:) keyEquivalent:@""];
        upd.target = self;
        upd.tag = 8;
        [menu addItem:upd];
    }

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Quit LoyaltyBase" action:@selector(onMenuAction:) keyEquivalent:@"q"];
    quit.target = self;
    quit.tag = 7;
    [menu addItem:quit];

    self.statusItem.menu = menu;
}

@end

int32_t lb_statusbar_set(int32_t visible, const uint8_t *state_json, size_t len, int32_t wake_fd) {
    @autoreleasepool {
        NSDictionary *dict = @{};
        if (state_json && len > 0) {
            NSData *data = [NSData dataWithBytes:state_json length:len];
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([parsed isKindOfClass:[NSDictionary class]]) {
                dict = (NSDictionary *)parsed;
            }
        }
        BOOL vis = visible != 0;
        if ([NSThread isMainThread]) {
            [[LBStatusBarController shared] applyVisible:vis state:dict wakeFd:wake_fd];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[LBStatusBarController shared] applyVisible:vis state:dict wakeFd:wake_fd];
            });
        }
        return 0;
    }
}

int32_t lb_statusbar_pop_action(void) {
    @autoreleasepool {
        return [[LBStatusBarController shared] popAction];
    }
}

void lb_app_activate(void) {
    @autoreleasepool {
        dispatch_block_t blk = ^{
            [NSApp activateIgnoringOtherApps:YES];
        };
        if ([NSThread isMainThread]) {
            blk();
        } else {
            dispatch_async(dispatch_get_main_queue(), blk);
        }
    }
}

static void *kLBAppearanceKVOContext = &kLBAppearanceKVOContext;

@interface LBAppearanceObserver : NSObject
@property (nonatomic, assign) int32_t wakeFd;
@property (nonatomic, assign) BOOL observingDistributed;
@property (nonatomic, assign) BOOL observingAppKVO;
@end

@implementation LBAppearanceObserver

+ (instancetype)shared {
    static LBAppearanceObserver *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[LBAppearanceObserver alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _wakeFd = -1;
        _observingDistributed = NO;
        _observingAppKVO = NO;
    }
    return self;
}

- (void)notifyWake {
    int32_t fd = -1;
    @synchronized(self) {
        fd = self.wakeFd;
    }
    if (fd >= 0) {
        uint8_t b = 1;
        ssize_t _ = write(fd, &b, 1);
        (void)_;
    }
}

- (void)attachAppKVOIfReady {
    if (![NSThread isMainThread]) return;
    @synchronized(self) {
        if (self.wakeFd < 0 || self.observingAppKVO || NSApp == nil) return;
        self.observingAppKVO = YES;
    }
    [NSApp addObserver:self
            forKeyPath:@"effectiveAppearance"
               options:0
               context:kLBAppearanceKVOContext];
}

- (void)handleDistributedThemeChange:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self attachAppKVOIfReady];
        [self notifyWake];
    });
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context == kLBAppearanceKVOContext) {
        [self notifyWake];
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)startWithWakeFd:(int32_t)wakeFd {
    BOOL needDist = NO;
    @synchronized(self) {
        self.wakeFd = wakeFd;
        if (!self.observingDistributed) {
            self.observingDistributed = YES;
            needDist = YES;
        }
    }
    if (needDist) {
        [[NSDistributedNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(handleDistributedThemeChange:)
                   name:@"AppleInterfaceThemeChangedNotification"
                 object:nil];
    }
    if ([NSThread isMainThread]) {
        [self attachAppKVOIfReady];
        [[LBStatusBarController shared] installAppMenuItemsWithWakeFd:wakeFd];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self attachAppKVOIfReady];
            [[LBStatusBarController shared] installAppMenuItemsWithWakeFd:wakeFd];
        });
    }
}

- (void)stop {
    BOOL removeDist = NO;
    BOOL removeKVO = NO;
    @synchronized(self) {
        self.wakeFd = -1;
        if (self.observingDistributed) {
            self.observingDistributed = NO;
            removeDist = YES;
        }
        if (self.observingAppKVO) {
            self.observingAppKVO = NO;
            removeKVO = YES;
        }
    }
    if (removeDist) {
        [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
    }
    if (removeKVO && NSApp != nil) {
        if ([NSThread isMainThread]) {
            [NSApp removeObserver:self forKeyPath:@"effectiveAppearance" context:kLBAppearanceKVOContext];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (NSApp != nil) {
                    [NSApp removeObserver:self forKeyPath:@"effectiveAppearance" context:kLBAppearanceKVOContext];
                }
            });
        }
    }
}

@end

int32_t lb_system_is_dark_mode(void) {
    @autoreleasepool {
        if (NSApp != nil && [NSThread isMainThread]) {
            [[LBAppearanceObserver shared] attachAppKVOIfReady];
            [[LBStatusBarController shared] installAppMenuItemsWithWakeFd:-1];
            if (NSApp.appearance == nil) {
                NSAppearanceName match = [NSApp.effectiveAppearance
                    bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
                return [match isEqualToString:NSAppearanceNameDarkAqua] ? 1 : 0;
            }
        }
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
        CFPropertyListRef val = CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesAnyApplication);
        if (val != NULL) {
            BOOL isDark = NO;
            if (CFGetTypeID(val) == CFStringGetTypeID()) {
                NSString *s = (__bridge NSString *)val;
                isDark = ([s caseInsensitiveCompare:@"Dark"] == NSOrderedSame);
            }
            CFRelease(val);
            return isDark ? 1 : 0;
        }
        return 0;
    }
}

void lb_appearance_start_observing(int32_t wake_fd) {
    @autoreleasepool {
        [[LBAppearanceObserver shared] startWithWakeFd:wake_fd];
    }
}

void lb_appearance_stop_observing(void) {
    @autoreleasepool {
        [[LBAppearanceObserver shared] stop];
    }
}

int32_t lb_list_printers(uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSString *n in [NSPrinter printerNames]) {
            if (n.length > 0) [names addObject:n];
        }
        NSString *defName = [NSPrintInfo sharedPrintInfo].printer.name ?: @"";
        return lb_shell_return_json(@{ @"default" : defName, @"printers" : names }, out_meta, meta_len);
    }
}

int32_t lb_desktop_open_files(
    const uint8_t *title,
    size_t title_len,
    const uint8_t *exts_csv,
    size_t exts_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    (void)title; (void)title_len; (void)exts_csv; (void)exts_len; (void)out_meta; (void)meta_len;
    return -1;
}

int32_t lb_desktop_open_url(const uint8_t *url, size_t url_len) {
    (void)url; (void)url_len;
    return -1;
}

int32_t lb_desktop_clipboard_read_png(uint64_t *out_meta, size_t meta_len) {
    (void)out_meta; (void)meta_len;
    return -1;
}
