#import <ApplicationServices/ApplicationServices.h>

// Since macOS 27.3, access is per target app. Without a target list this only
// reports whether any app is allowed.
static BOOL controlAllowed(NSArray<NSString *> *bundleIDs, BOOL prompt) {
    NSMutableDictionary *options = [NSMutableDictionary dictionary];
    options[(__bridge NSString *)kAXTrustedCheckOptionPrompt] = @(prompt);
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270300
    if (@available(macOS 27.3, *))
        options[(__bridge NSString *)kAXTrustedCheckOptionTargetBundleIdentifier] = bundleIDs;
#else
    (void)bundleIDs;  // Needs the 27.3 SDK; builds with older ones can't check per app.
#endif
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

static BOOL promptOpen(void) {
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, 0));
    for (NSDictionary *window in list) {
        NSRunningApplication *app = [NSRunningApplication
            runningApplicationWithProcessIdentifier:[window[@"kCGWindowOwnerPID"] intValue]];
        if ([app.bundleIdentifier isEqual:@"com.apple.accessibility.universalAccessAuthWarn"]) return YES;
    }
    return NO;
}

@interface Placement : NSObject
@property(strong) Pair *pair;
@property(strong) NSNumber *number, *pid, *space;
@property(strong) id element;
@property CGRect frame;
@end
@implementation Placement
@end

// Returns nil if WindowServer can't be read, so callers don't mistake that for no windows.
static NSArray<NSDictionary *> *visibleWindows(void) {
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, 0));
    if (!list) return nil;
    NSMutableArray *windows = [NSMutableArray array];
    for (NSDictionary *window in list) {
        CGRect rect;
        if ([window[@"kCGWindowLayer"] intValue] || ![window[@"kCGWindowAlpha"] doubleValue] ||
            !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[@"kCGWindowBounds"], &rect))
            continue;
        [windows addObject:@{@"number": window[@"kCGWindowNumber"], @"pid": window[@"kCGWindowOwnerPID"],
                             @"frame": [NSValue valueWithRect:rect]}];
    }
    return windows;
}

static NSDictionary *visibleFrames(void) {
    NSArray *windows = visibleWindows();
    if (!windows) return nil;
    NSMutableDictionary *frames = [NSMutableDictionary dictionary];
    for (NSDictionary *window in windows) frames[window[@"number"]] = window[@"frame"];
    return frames;
}

static Pair *pairAt(NSArray<Pair *> *pairs, CGRect frame) {
    for (Pair *pair in pairs)
        if (CGRectContainsPoint(pair.bounds, CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)))) return pair;
    return nil;
}

// Apps with windows on the KVM screens, whether those are physical or virtual.
static NSArray<NSRunningApplication *> *windowOwners(NSArray<Pair *> *pairs) {
    NSMutableOrderedSet *pids = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *window in visibleWindows())
        if (pairAt(pairs, [window[@"frame"] rectValue])) [pids addObject:window[@"pid"]];
    NSMutableArray *apps = [NSMutableArray array];
    for (NSNumber *pid in pids) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
        if (app && app.activationPolicy == NSApplicationActivationPolicyRegular && !app.hidden) [apps addObject:app];
    }
    return apps;
}

// Reads positions without Accessibility, so it is cheap enough to run every second.
static NSArray<Placement *> *snapshot(NSArray<Pair *> *pairs) {
    NSArray *windows = visibleWindows();
    if (!windows) return nil;
    NSMutableArray *saved = [NSMutableArray array];
    for (NSDictionary *window in windows) {
        CGRect frame = [window[@"frame"] rectValue];
        Pair *pair = pairAt(pairs, frame);
        if (!pair) continue;
        Placement *p = [Placement new];
        p.pair = pair;
        p.frame = frame;
        p.number = window[@"number"];
        p.pid = window[@"pid"];
        [saved addObject:p];
    }
    return saved;
}

// Finds the Accessibility element of each window. Apps may not list windows
// that are on a hidden Space.
static void attach(NSArray<Placement *> *saved) {
    AXError (*windowID)(AXUIElementRef, CGWindowID *) = dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *apps = [NSMutableDictionary dictionary];
    for (Placement *p in saved) {
        if (p.element || !p.pid) continue;
        if (!apps[p.pid]) apps[p.pid] = [NSMutableDictionary dictionary];
        apps[p.pid][p.number] = p;
    }
    for (NSNumber *pid in apps) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
        // Touching an app KVMory may not control makes macOS prompt again.
        if (!windowID || !app.bundleIdentifier || !controlAllowed(@[app.bundleIdentifier], NO)) continue;
        AXUIElementRef owner = AXUIElementCreateApplication(pid.intValue);
        AXUIElementSetMessagingTimeout(owner, .25);
        CFTypeRef windows = NULL;
        AXError result = AXUIElementCopyAttributeValue(owner, kAXWindowsAttribute, &windows);
        CFRelease(owner);
        if (result) continue;
        for (id element in CFBridgingRelease(windows)) {
            AXUIElementRef window = (__bridge AXUIElementRef)element;
            CGWindowID number;
            if (windowID(window, &number)) continue;
            Placement *p = apps[pid][@(number)];
            if (!p) continue;
            AXUIElementSetMessagingTimeout(window, 1);
            CFTypeRef full = NULL;
            if (!AXUIElementCopyAttributeValue(window, CFSTR("AXFullScreen"), &full) &&
                [CFBridgingRelease(full) boolValue]) continue;
            p.element = element;
        }
    }
}

static NSArray<Placement *> *capture(NSArray<Pair *> *pairs) {
    NSArray<Placement *> *windows = snapshot(pairs);
    if (!windows || !dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow")) return nil;
    attach(windows);
    NSMutableArray *saved = [NSMutableArray array];
    for (Placement *p in windows)
        if (p.element) [saved addObject:p];
    return saved;
}

static NSSet<NSNumber *> *windowNumbers(void) {
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll, 0));
    return list ? [NSSet setWithArray:[list valueForKey:@"kCGWindowNumber"]] : nil;
}

// Mirror followers show their source's windows instead of their own. Returns
// nil if the displays can't be read.
static NSSet<NSString *> *onlineDisplays(void) {
    NSMutableSet *keys = [NSMutableSet set];
    Display ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) return nil;
    for (uint32_t i = 0; i < count; i++) {
        NSString *key = identity(ids[i]);
        if (key && !CGDisplayMirrorsDisplay(ids[i])) [keys addObject:key];
    }
    return keys;
}

// Windows the user put away: their app is hidden, or they're minimized. Only
// windows with a known Accessibility element can be seen to be minimized.
static BOOL leftAlone(Placement *p) {
    if ([NSRunningApplication runningApplicationWithProcessIdentifier:p.pid.intValue].hidden) return YES;
    if (!p.element) return NO;
    CFTypeRef minimized = NULL;
    return !AXUIElementCopyAttributeValue((__bridge AXUIElementRef)p.element, kAXMinimizedAttribute, &minimized) &&
        [CFBridgingRelease(minimized) boolValue];
}

// Saved windows that macOS moved: visible somewhere else, or on a hidden Space
// of another display. Minimized windows, hidden apps and the desktop's own
// other Spaces are left alone. Returns nil if windows or displays can't be read.
// Windows whose desktop is briefly offline can't be restored yet but aren't in
// place either, so they're counted in unavailable. A monitor that is away on
// Stop is skipped on purpose.
static NSArray<Placement *> *displaced(NSArray<Placement *> *saved, BOOL virtual, NSUInteger *unavailable) {
    int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    CFArrayRef (*displaySpaces)(int) = dlsym(RTLD_DEFAULT, "CGSCopyManagedDisplaySpaces");
    CFArrayRef (*windowSpaces)(int, int, CFArrayRef) = dlsym(RTLD_DEFAULT, "CGSCopySpacesForWindows");
    NSDictionary *frames = visibleFrames();
    NSSet *exists = windowNumbers(), *online = onlineDisplays();
    if (!frames || !exists || !online) return nil;
    NSMutableDictionary *current = [NSMutableDictionary dictionary], *owned = [NSMutableDictionary dictionary];
    if (connection && displaySpaces && windowSpaces) {
        for (NSDictionary *screen in CFBridgingRelease(displaySpaces(connection()))) {
            NSString *key = screen[@"Display Identifier"];
            if (!key) continue;
            if (![screen[@"Current Space"][@"type"] intValue]) current[key] = screen[@"Current Space"][@"ManagedSpaceID"];
            owned[key] = [NSSet setWithArray:[screen[@"Spaces"] valueForKey:@"ManagedSpaceID"]];
        }
    }
    NSMutableArray *moved = [NSMutableArray array];
    for (Placement *p in saved) {
        NSValue *now = frames[p.number];
        NSString *key = virtual ? identity(p.pair.desktop.displayID) : p.pair.key;
        if (![exists containsObject:p.number]) continue;
        if (!key || ![online containsObject:key]) {
            if (virtual && unavailable && (now || !leftAlone(p))) (*unavailable)++;
            continue;
        }
        if (now && CGRectEqualToRect(now.rectValue, p.frame)) continue;
        p.space = nil;
        if (!now) {
            if (!owned[key]) continue;
            NSArray *spaces = CFBridgingRelease(windowSpaces(connection(), 7, (__bridge CFArrayRef)@[p.number]));
            if (!spaces.count || [owned[key] intersectsSet:[NSSet setWithArray:spaces]] || leftAlone(p)) continue;
            p.space = current[key];
        }
        [moved addObject:p];
    }
    return moved;
}

static void restore(NSArray<Placement *> *saved, BOOL virtual) {
    int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    void (*move)(int, CFArrayRef, uint64_t) = dlsym(RTLD_DEFAULT, "CGSMoveWindowsToManagedSpace");
    NSArray<Placement *> *moving = displaced(saved, virtual, NULL);
    // Windows saved without Accessibility can only be seen to be minimized once
    // found, so look for those on other Spaces before moving them.
    attach(moving);
    BOOL hidden = NO;
    for (Placement *p in moving) {
        if (!p.space || !connection || !move || leftAlone(p)) continue;
        move(connection(), (__bridge CFArrayRef)@[p.number], p.space.unsignedLongLongValue);
        hidden = YES;
    }
    // Apps may only list a window once it is on a visible Space.
    if (hidden) {
        [NSThread sleepForTimeInterval:.2];
        attach(moving);
    }
    for (Placement *p in moving) {
        if (leftAlone(p)) continue;
        if (!p.element) {
            logEvent(@"Can't restore window %@ of %@: not available through Accessibility", p.number,
                [NSRunningApplication runningApplicationWithProcessIdentifier:p.pid.intValue].localizedName);
            continue;
        }
        AXUIElementRef window = (__bridge AXUIElementRef)p.element;
        CGRect frame = p.frame;
        AXValueRef position = AXValueCreate(kAXValueCGPointType, &frame.origin);
        AXValueRef size = AXValueCreate(kAXValueCGSizeType, &frame.size);
        AXUIElementSetAttributeValue(window, kAXPositionAttribute, position);
        AXUIElementSetAttributeValue(window, kAXSizeAttribute, size);
        AXUIElementSetAttributeValue(window, kAXPositionAttribute, position);
        CFRelease(position);
        CFRelease(size);
    }
}

static NSUInteger missing(NSArray<Placement *> *saved, BOOL virtual) {
    NSUInteger unavailable = 0;
    NSArray *moved = displaced(saved, virtual, &unavailable);
    return moved ? moved.count + unavailable : saved.count;
}
