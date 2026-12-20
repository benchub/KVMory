#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>

// Private CoreGraphics classes, resolved at runtime.
@interface CGVirtualDisplayDescriptor : NSObject
@property(copy) NSString *name;
@property uint32_t vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property CGPoint whitePoint, redPrimary, greenPrimary, bluePrimary;
@property(strong) dispatch_queue_t queue;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)w height:(uint32_t)h refreshRate:(double)hz;
@end
@interface CGVirtualDisplaySettings : NSObject
@property uint32_t hiDPI;
@property(copy) NSArray *modes;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly) CGDirectDisplayID displayID;
@end

typedef CGDirectDisplayID Display;

static const uint32_t desktopVendor = 0xF0F0;

// WindowServer exposes additional modes omitted by CGDisplayCopyAllDisplayModes.
typedef struct {
    uint32_t number, flags, width, height;
    uint32_t reserved[48];
    float scale;
} ServerMode;

// Display changes are hard to reconstruct afterwards, so KVMory logs them to
// KVMory.log in the user's temporary folder.
static void logEvent(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void logEvent(NSString *format, ...) {
    static FILE *file;
    static NSDateFormatter *clock;
    if (!file) {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"KVMory.log"];
        NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
        if (!(file = fopen(path.fileSystemRepresentation, info.fileSize > (5 << 20) ? "w" : "a"))) return;
        clock = [NSDateFormatter new];
        clock.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    }
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    fprintf(file, "%s %s\n", [clock stringFromDate:NSDate.date].UTF8String, line.UTF8String);
    fflush(file);
}

// macOS saves an arrangement for each set of connected screens and reapplies it
// whenever that set comes back, such as when the KVM removes one monitor. Saving
// ours keeps the desktops from moving then. Sets without KVMory's desktops are
// unaffected. If saving fails, the change lasts until KVMory quits.
static CGError reconfigure(NSString *what, BOOL save, CGError (^change)(CGDisplayConfigRef config)) {
    CGConfigureOption options[] = {kCGConfigurePermanently, kCGConfigureForAppOnly};
    CGError err = kCGErrorFailure;
    for (int i = save ? 0 : 1; i < 2; i++) {
        CGDisplayConfigRef config = NULL;
        if ((err = CGBeginDisplayConfiguration(&config))) break;
        // Don't call CGConfigureDisplayFadeEffect: WindowServer rejects any change
        // that includes a fade with kCGErrorNotImplemented (1006).
        if ((err = change(config))) {
            CGCancelDisplayConfiguration(config);
            logEvent(@"%@: error %d", what, err);
            break;
        }
        err = CGCompleteDisplayConfiguration(config, options[i]);
        logEvent(@"%@ (%@): error %d", what, i ? @"this session" : @"saved", err);
        if (!err) break;
    }
    return err;
}

static BOOL selectExactMode(Display source, CGSize size, CGSize pixels, BOOL save) {
    CGError (*countModes)(Display, int *) = dlsym(RTLD_DEFAULT, "CGSGetNumberOfDisplayModes");
    CGError (*describe)(Display, int, ServerMode *, int) =
        dlsym(RTLD_DEFAULT, "CGSGetDisplayModeDescriptionOfLength");
    CGError (*configure)(CGDisplayConfigRef, Display, uint32_t) =
        dlsym(RTLD_DEFAULT, "CGSConfigureDisplayMode");
    int count = 0;
    if (!countModes || !describe || !configure || countModes(source, &count)) return NO;
    for (int i = 0; i < count; i++) {
        ServerMode mode = {0};
        if (describe(source, i, &mode, sizeof(mode)) ||
            mode.width != size.width || mode.height != size.height ||
            mode.width * mode.scale != pixels.width || mode.height * mode.scale != pixels.height)
            continue;
        uint32_t number = mode.number;
        NSString *what = [NSString stringWithFormat:@"Display %u: server mode %u", source, number];
        if (!reconfigure(what, save, ^CGError(CGDisplayConfigRef config) { return configure(config, source, number); }))
            return YES;
    }
    return NO;
}

static NSString *identity(Display screen) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(screen);
    if (!uuid) return nil;
    NSString *value = CFBridgingRelease(CFUUIDCreateString(NULL, uuid));
    CFRelease(uuid);
    return value;
}

@interface Pair : NSObject
@property(copy) NSString *key;
@property CGRect bounds;
@property CGSize mm, pixels;
@property double hz;
@property NSUInteger modeTries;
@property(strong) CGVirtualDisplay *desktop;
@end

@implementation Pair
- (BOOL)matchesSize:(CGSize)size pixels:(CGSize)pixels {
    return CGSizeEqualToSize(size, _bounds.size) && CGSizeEqualToSize(pixels, _pixels);
}

- (BOOL)matchesMode:(CGDisplayModeRef)mode {
    return mode && [self matchesSize:CGSizeMake(CGDisplayModeGetWidth(mode), CGDisplayModeGetHeight(mode))
                              pixels:CGSizeMake(CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode))];
}

- (BOOL)matchesDisplay:(Display)screen {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(screen);
    BOOL matches = [self matchesMode:mode] && CGSizeEqualToSize(CGDisplayBounds(screen).size, _bounds.size);
    if (mode) CGDisplayModeRelease(mode);
    return matches;
}

// Returns whether the desktop has the monitor's resolution, after asking for it
// if not. A new desktop has no mode for a moment, and WindowServer can apply a
// new mode after the change returns, so callers check again later.
- (BOOL)prepareDesktop {
    Display source = _desktop.displayID;
    if ([self matchesDisplay:source]) {
        _modeTries = 0;
        return YES;
    }
    CGDisplayModeRef current = CGDisplayCopyDisplayMode(source);
    CGRect bounds = CGDisplayBounds(source);
    logEvent(@"Display %u is %zux%zu (%zux%zu pixels) at %@%@", source,
        current ? CGDisplayModeGetWidth(current) : 0, current ? CGDisplayModeGetHeight(current) : 0,
        current ? CGDisplayModeGetPixelWidth(current) : 0, current ? CGDisplayModeGetPixelHeight(current) : 0,
        NSStringFromRect(bounds), CGDisplayIsInMirrorSet(source) ? @", mirrored" : @"");
    if (!current) return NO;
    CGDisplayModeRelease(current);
    if (CGDisplayIsInMirrorSet(source)) return NO;
    // Alternate with a change for this session only, in case saving doesn't apply it.
    BOOL save = _modeTries++ % 2 == 0;
    NSString *what = [NSString stringWithFormat:@"Display %u: mode %.0fx%.0f", source,
        _bounds.size.width, _bounds.size.height];
    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    for (int pass = 0; pass < 2; pass++) {
        NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(source,
            pass ? (__bridge CFDictionaryRef)options : NULL));
        for (id entry in modes) {
            CGDisplayModeRef mode = (__bridge CGDisplayModeRef)entry;
            if ([self matchesMode:mode] && !reconfigure(what, save, ^CGError(CGDisplayConfigRef config) {
                    return CGConfigureDisplayWithDisplayMode(config, source, mode, NULL);
                }))
                return [self matchesDisplay:source];
        }
    }
    return selectExactMode(source, _bounds.size, _pixels, save) && [self matchesDisplay:source];
}

- (BOOL)create:(uint32_t)slot {
    CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
    d.name = [NSString stringWithFormat:@"KVMory %u", slot];
    d.queue = dispatch_get_main_queue();
    d.vendorID = desktopVendor;
    d.productID = 100 + slot;
    d.serialNum = slot;
    d.sizeInMillimeters = _mm;
    d.maxPixelsWide = _pixels.width;
    d.maxPixelsHigh = _pixels.height;
    d.whitePoint = CGPointMake(.3127, .3290);
    d.redPrimary = CGPointMake(.64, .33);
    d.greenPrimary = CGPointMake(.30, .60);
    d.bluePrimary = CGPointMake(.15, .06);
    CGVirtualDisplaySettings *settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
    BOOL retina = _pixels.width == 2 * _bounds.size.width;
    CGVirtualDisplayMode *mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc]
        initWithWidth:_bounds.size.width height:_bounds.size.height refreshRate:_hz];
    if (!d || !settings || !mode) return NO;
    settings.hiDPI = retina;
    settings.modes = @[mode];
    _desktop = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    return [_desktop applySettings:settings] && _desktop.displayID;
}
@end

#import "Windows.m"
#import "Spaces.m"
#import "Interface.m"

@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(strong) NSArray<Placement *> *pending, *layout;
@property NSUInteger failed, restores, settled;
@property(strong) NSStatusItem *item;
@property(strong) NSMenuItem *status, *toggle;
@property(strong) NSArray<Pair *> *pairs;
@property(strong) NSSet<NSString *> *screensOnline;
@property(strong) NSDictionary<NSString *, NSValue *> *otherOrigins;
@property(strong) id<NSObject> activity;
@property(strong) SpaceSwitcher *spaces;
@property(strong) NSWindow *setup;
@property(strong) MonitorMap *map;
@property(strong) NSTimer *gate;
@property(strong) NSDate *startedAt;
@property(copy) NSString *waiting, *logged;
@property NSUInteger attempts, changes;
@property BOOL ready, established, restoringOrigins;
- (void)displaysChanged:(BOOL)done;
@end

// CoreGraphics can report changes on another thread.
static void displaysChanged(Display display, CGDisplayChangeSummaryFlags flags, void *context) {
    App *app = (__bridge App *)context;
    BOOL done = !(flags & kCGDisplayBeginConfigurationFlag);
    dispatch_async(dispatch_get_main_queue(), ^{
        logEvent(@"Display %u changed (flags 0x%x)", display, flags);
        [app displaysChanged:done];
    });
}

static NSString *describe(Display screen) {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(screen);
    CGRect bounds = CGDisplayBounds(screen);
    NSString *text = [NSString stringWithFormat:@"%u %.0fx%.0f@(%.0f,%.0f) %zux%zupx mirrors %u%@", screen,
        bounds.size.width, bounds.size.height, bounds.origin.x, bounds.origin.y,
        mode ? CGDisplayModeGetPixelWidth(mode) : 0, mode ? CGDisplayModeGetPixelHeight(mode) : 0,
        CGDisplayMirrorsDisplay(screen), CGDisplayIsAsleep(screen) ? @" asleep" : @""];
    if (mode) CGDisplayModeRelease(mode);
    return text;
}

static const NSUInteger maxAttempts = 8;
// A new desktop can take a few seconds to accept its resolution.
static const NSTimeInterval startTimeout = 10;

@implementation App
// Runs before the next snapshot could record windows that macOS moved while
// the screens changed. A KVM can drop one monitor well under a second before
// the other, so check soon: putting the desktops back while that set of
// screens exists saves it for next time.
- (void)displaysChanged:(BOOL)done {
    if (!_pairs) return;
    [self hold];
    if (!done || !_established) return;
    NSUInteger change = ++_changes;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
        if (change == self.changes) [self sync];
    });
}

- (void)show:(NSString *)message {
    if (_gate) message = _waiting;
    BOOL changed = ![message isEqual:_status.title];
    if (changed) logEvent(@"Status: %@", message);
    if (!_item) return NSLog(@"%@", message);
    BOOL mirrored = _ready && !_pending;
    if (changed) {
        _status.title = message;
        NSColor *light = _gate ? NSColor.systemOrangeColor : !_pairs ? NSColor.tertiaryLabelColor :
            (mirrored && !_failed ? NSColor.systemGreenColor : NSColor.systemOrangeColor);
        _status.view = menuHeader(message, light);
        _toggle.image = symbol(_gate ? @"xmark" : _pairs ? @"stop.fill" : @"play.fill");
        _item.button.image = symbol(_gate ? @"lock.display" : mirrored ? @"display.2" : @"display");
    }
    _item.button.toolTip = message;
    _item.button.accessibilityLabel = [@"KVMory: " stringByAppendingString:message];
    _item.button.title = _gate ? @"KVM ?" : (mirrored ?
        [NSString stringWithFormat:@"KVM %lu/%lu", (unsigned long)_pairs.count, (unsigned long)_pairs.count] :
        (_pairs ? @"KVM …" : @"KVM"));
    _toggle.title = _gate ? @"Cancel" : (_pairs ? @"Stop" : @"Start");
}

// Where the screens KVMory doesn't manage are, including the built-in display.
- (NSDictionary<NSString *, NSValue *> *)originsOfOthers {
    NSMutableSet *ours = [NSMutableSet set];
    for (Pair *p in _pairs) {
        [ours addObject:p.key];
        NSString *desktop = p.desktop ? identity(p.desktop.displayID) : nil;
        if (desktop) [ours addObject:desktop];
    }
    NSMutableDictionary *origins = [NSMutableDictionary dictionary];
    Display ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) return nil;
    for (uint32_t i = 0; i < count; i++) {
        NSString *key = identity(ids[i]);
        if (key && ![ours containsObject:key] && !CGDisplayMirrorsDisplay(ids[i]))
            origins[key] = [NSValue valueWithPoint:CGDisplayBounds(ids[i]).origin];
    }
    return origins;
}

// Keeps the last layout to put back once the screens are arranged again.
- (void)hold {
    if (!_pending) _pending = _layout;
    _restores = _settled = 0;
}

- (BOOL)startupExpired {
    return !_established && _startedAt.timeIntervalSinceNow <= -startTimeout;
}

- (void)waitForDisplays:(NSString *)message {
    [self hold];
    if (![self startupExpired]) return [self show:message];
    [self stop];
    [self show:[NSString stringWithFormat:@"Startup timed out: %@", message]];
}

- (BOOL)stop {
    [self endGate];
    _changes++;
    CGDisplayRemoveReconfigurationCallback(displaysChanged, (__bridge void *)self);
    if (_activity) [NSProcessInfo.processInfo endActivity:_activity];
    _activity = nil;
    NSArray *saved = _pending ?: (_established ? capture(_pairs) : nil);
    BOOL captureFailed = _established && !saved;
    if (captureFailed) saved = _layout;
    _pending = _layout = nil;
    _ready = _established = NO;
    // Releasing the sources tears down their temporary mirror sets.
    for (Pair *p in _pairs) p.desktop = nil;
    [_spaces stop];
    _pairs = nil;
    logEvent(@"Stopping; restoring %lu windows", (unsigned long)saved.count);
    if (saved.count) {
        [NSThread sleepForTimeInterval:.8];
        // macOS and apps can keep moving windows for a moment after the desktops go away.
        NSUInteger moved = saved.count;
        for (int pass = 1; pass <= 3 && moved; pass++) {
            restore(saved, NO);
            [NSThread sleepForTimeInterval:.5];
            moved = missing(saved, NO);
            logEvent(@"Restore pass %d: %lu windows not restored", pass, (unsigned long)moved);
        }
        if (moved) {
            [self show:@"Stopped; some windows could not be restored"];
            return NO;
        }
    }
    if (captureFailed) {
        [self show:@"Stopped; could not read the latest window positions"];
        return NO;
    }
    [self show:@"Stopped"];
    return YES;
}

static NSString *const selectionKey = @"Displays", *const namesKey = @"DisplayNames";

static NSArray<NSString *> *selectedKeys(void) {
    NSArray *keys = [NSUserDefaults.standardUserDefaults stringArrayForKey:selectionKey];
    return [keys ?: @[] sortedArrayUsingSelector:@selector(compare:)];
}

static NSString *nameOf(NSString *key) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:namesKey][key] ?: key;
}

// Pairs for the chosen monitors, in a fixed order: each desktop's slot, and so
// its identity to macOS, depends only on the selection, not on which screens
// happen to be connected.
- (NSArray<Pair *> *)screens {
    NSArray<NSString *> *keys = selectedKeys();
    if (!keys.count) {
        [self show:@"Choose monitors first"];
        return nil;
    }
    NSMutableDictionary<NSString *, Pair *> *found = [NSMutableDictionary dictionary];
    for (NSScreen *screen in NSScreen.screens) {
        Display id = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        NSString *key = identity(id);
        if (![keys containsObject:key]) continue;
        if (CGDisplayIsInMirrorSet(id)) {
            [self show:[NSString stringWithFormat:@"Turn off mirroring for %@ first", nameOf(key)]];
            return nil;
        }
        Pair *p = [Pair new];
        p.key = key;
        p.bounds = CGDisplayBounds(id);
        p.mm = CGDisplayScreenSize(id);
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
        if (!mode || CGDisplayRotation(id) != 0) {
            if (mode) CGDisplayModeRelease(mode);
            [self show:[NSString stringWithFormat:@"%@ must not be rotated", nameOf(key)]];
            return nil;
        }
        p.pixels = CGSizeMake(CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode));
        p.hz = CGDisplayModeGetRefreshRate(mode) ?: 60;
        CGDisplayModeRelease(mode);
        found[key] = p;
    }
    NSMutableArray<Pair *> *pairs = [NSMutableArray array];
    NSMutableArray<NSString *> *absent = [NSMutableArray array];
    for (NSString *key in keys) {
        if (found[key]) [pairs addObject:found[key]];
        else [absent addObject:nameOf(key)];
    }
    if (absent.count) {
        [self show:[NSString stringWithFormat:@"Connect %@ first", [absent componentsJoinedByString:@" and "]]];
        return nil;
    }
    return pairs;
}

- (void)chooseMonitors:(id)sender {
    if (_pairs || _gate) return;
    if (_setup) {
        [NSApp activate];
        return [_setup makeKeyAndOrderFront:nil];
    }
    NSMutableDictionary *names = [[NSUserDefaults.standardUserDefaults dictionaryForKey:namesKey] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *details = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSValue *> *screens = [NSMutableDictionary dictionary];
    _map = [MonitorMap new];
    for (NSScreen *screen in NSScreen.screens) {
        Display id = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        NSString *key = identity(id);
        if (!key || CGDisplayIsBuiltin(id) || CGDisplayVendorNumber(id) == desktopVendor) continue;
        names[key] = screen.localizedName;
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
        CGRect b = CGDisplayBounds(id);
        screens[key] = [NSValue valueWithRect:b];
        _map.layoutBounds = NSUnionRect(_map.layoutBounds, b);
        NSString *size = [NSString stringWithFormat:@"%.0f × %.0f", b.size.width, b.size.height];
        details[key] = size;
        if (mode) {
            size_t width = CGDisplayModeGetPixelWidth(mode), height = CGDisplayModeGetPixelHeight(mode);
            details[key] = width == b.size.width && height == b.size.height ?
                [size stringByAppendingString:@" pixels"] :
                [NSString stringWithFormat:@"%@  ·  %zu × %zu pixels", size, width, height];
            CGDisplayModeRelease(mode);
        }
        [keys addObject:key];
    }
    NSArray *selected = selectedKeys();
    for (NSString *key in selected)
        if (![keys containsObject:key]) {
            [keys addObject:key];
            details[key] = @"Not connected";
        }
    [NSUserDefaults.standardUserDefaults setObject:names forKey:namesKey];

    NSMutableArray<NSButton *> *boxes = [NSMutableArray array];
    for (NSString *key in keys) {
        NSButton *box = [NSButton checkboxWithTitle:@"" target:_map action:@selector(selectionChanged:)];
        box.tag = boxes.count + 1;
        box.identifier = key;
        box.state = [selected containsObject:key] ? NSControlStateValueOn : NSControlStateValueOff;
        [boxes addObject:box];
    }
    _map.screens = screens;
    _map.boxes = boxes;
    _setup = monitorWindow(_map, names, details, self);
    _setup.delegate = self;
    [_setup center];
    [NSApp activate];
    [_setup makeKeyAndOrderFront:nil];
}

- (void)saveMonitors:(id)sender {
    NSMutableArray *keys = [NSMutableArray array];
    for (NSButton *box in _map.boxes)
        if (box.state == NSControlStateValueOn) [keys addObject:box.identifier];
    [NSUserDefaults.standardUserDefaults setObject:keys forKey:selectionKey];
    logEvent(@"Chose monitors: %@", [keys componentsJoinedByString:@", "]);
    [_setup close];
    [self show:keys.count ? @"Ready" : @"Choose monitors first"];
}

- (void)windowWillClose:(NSNotification *)note {
    if (note.object == _setup) {
        _setup = nil;
        _map = nil;
    }
}

- (void)start {
    _pairs = [self screens];
    if (!_pairs) return;
    _attempts = 0;
    _failed = 0;
    _restores = _settled = 0;
    _layout = nil;
    _logged = nil;
    _screensOnline = nil;
    _otherOrigins = [self originsOfOthers];
    if (!_otherOrigins) {
        _pairs = nil;
        return [self show:@"Cannot read display positions"];
    }
    _pending = capture(_pairs);
    if (!_pending) {
        _pairs = nil;
        return [self show:@"Cannot read window positions on this macOS"];
    }
    _layout = _pending;
    logEvent(@"Starting; captured %lu windows", (unsigned long)_pending.count);
    CGDisplayRegisterReconfigurationCallback(displaysChanged, (__bridge void *)self);
    // App Nap could delay the once-a-second check after a KVM switch.
    _activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                                             reason:@"Keeping monitors mirrored"];
    _startedAt = NSDate.date;
    uint32_t slot = 0;
    for (Pair *p in _pairs) {
        if (![p create:++slot]) {
            [self stop];
            return [self show:@"Could not create virtual displays"];
        }
        logEvent(@"Created desktop %u for %@", p.desktop.displayID, p.key);
    }
    if (!_spaces) _spaces = [SpaceSwitcher new];
    [_spaces startWithPairs:_pairs];
    [self show:@"Preparing desktops..."];
    // Until the desktops have their resolutions, macOS shows them as it last
    // saw them, which can squeeze windows. Start changing them soon.
    NSUInteger change = ++_changes;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        if (change == self.changes) [self sync];
    });
}

// A KVM switch can move only an unselected screen. Remember the transition
// until the arrangement settles, but accept user edits between switches.
- (void)noteOnlineScreens:(NSSet<NSString *> *)screens {
    if ([screens isEqual:_screensOnline]) return;
    _attempts = 0;
    [self hold];
    for (Pair *p in _pairs)
        if ([screens containsObject:p.key] != [_screensOnline containsObject:p.key]) _restoringOrigins = YES;
    _screensOnline = screens;
}

- (BOOL)otherScreensMoved:(NSDictionary<NSString *, NSValue *> *)origins {
    if (!_restoringOrigins) return NO;
    for (NSString *key in _otherOrigins)
        if (origins[key] && ![origins[key] isEqual:_otherOrigins[key]]) return YES;
    return NO;
}

- (void)sync {
    if (!_pairs) return;
    _ready = NO;
    // Mirror followers disappear from NSScreen but remain online.
    Display ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess)
        return [self waitForDisplays:@"Cannot read displays"];
    NSMutableDictionary *online = [NSMutableDictionary dictionary];
    for (uint32_t i = 0; i < count; i++) {
        NSString *key = identity(ids[i]);
        if (key) online[key] = @(ids[i]);
    }
    [self noteOnlineScreens:[NSSet setWithArray:online.allKeys]];
    NSMutableArray *states = [NSMutableArray array];
    for (Pair *p in _pairs) {
        Display monitor = [online[p.key] unsignedIntValue];
        [states addObject:[NSString stringWithFormat:@"monitor %@, desktop %@",
            monitor ? describe(monitor) : @"away", describe(p.desktop.displayID)]];
    }
    NSString *summary = [states componentsJoinedByString:@"; "];
    if (![summary isEqual:_logged]) logEvent(@"Screens: %@", summary);
    _logged = summary;
    unsigned connected = 0;
    BOOL needsChange = NO;
    Pair *mismatch = nil;
    Display unpair = kCGNullDirectDisplay;
    for (Pair *p in _pairs) {
        Display source = p.desktop.displayID;
        if (!CGDisplayIsOnline(source)) return [self waitForDisplays:@"Waiting for virtual desktops"];
        Display monitor = [online[p.key] unsignedIntValue];
        if (!monitor && !_established) return [self waitForDisplays:@"Waiting for the chosen monitors"];
        // Sleeping displays report no mirrors until they wake.
        if (CGDisplayIsAsleep(source) || (monitor && CGDisplayIsAsleep(monitor))) {
            _attempts = 0;
            return [self waitForDisplays:@"Waiting for displays to wake"];
        }
        if ((monitor && ![p matchesDisplay:monitor]) || ![p prepareDesktop]) {
            mismatch = p;
            if (monitor && CGDisplayMirrorsDisplay(monitor) == source) unpair = monitor;
            break;
        }
        if (monitor) {
            connected++;
            if (CGDisplayMirrorsDisplay(monitor) != source) needsChange = YES;
        }
        if (!CGRectEqualToRect(CGDisplayBounds(source), p.bounds)) needsChange = YES;
    }
    // A saved arrangement can mirror a monitor and its desktop at another
    // resolution, which can't be fixed while they're mirrored. Separate them first.
    if (unpair && ![self startupExpired] && _attempts++ < maxAttempts) {
        [self hold];
        NSString *what = [NSString stringWithFormat:@"Display %u: stop mirroring", unpair];
        CGError err = reconfigure(what, YES, ^CGError(CGDisplayConfigRef config) {
            return CGConfigureDisplayMirrorOfDisplay(config, unpair, kCGNullDirectDisplay);
        });
        return [self show:err ? [NSString stringWithFormat:@"Display error %d; retrying", err] : @"Arranging screens..."];
    }
    // Once mirroring has worked, tearing it down would scatter the windows, so
    // problems after that only pause KVMory until Stop.
    if (mismatch && !_established) {
        if (![self startupExpired]) {
            [self hold];
            return [self show:@"Preparing desktops..."];
        }
        [self stop];
        return [self show:[NSString stringWithFormat:
            @"Stopped: need %.0fx%.0f desktop, %.0fx%.0f pixels", mismatch.bounds.size.width,
            mismatch.bounds.size.height, mismatch.pixels.width, mismatch.pixels.height]];
    }
    // Changing screens can pull windows off the desktops, so keep the last
    // mirrored layout until the screens are arranged again.
    if (mismatch) {
        [self hold];
        // A pair still mirrored at another resolution has used up its tries.
        if (!unpair) _attempts = 0;
        return [self show:[NSString stringWithFormat:
            @"Waiting for a screen to return to %.0fx%.0f", mismatch.bounds.size.width, mismatch.bounds.size.height]];
    }
    NSDictionary *origins = nil;
    if (!needsChange && (_restoringOrigins || connected == _pairs.count)) {
        origins = [self originsOfOthers];
        if (!origins) return [self waitForDisplays:@"Cannot read display positions"];
        needsChange = [self otherScreensMoved:origins];
    }
    if (!needsChange) {
        _attempts = 0;
        _ready = connected == _pairs.count;
        if (_ready) {
            _established = YES;
            if (!_restoringOrigins) _otherOrigins = origins;
        }
        // macOS and apps can keep moving windows for a moment after the screens
        // change, even onto the built-in display while the monitors are away.
        if (_pending) {
            NSUInteger moved = missing(_pending, YES);
            if (moved && _restores < 3) {
                _restores++;
                _settled = 0;
                logEvent(@"Restoring %lu of %lu windows", (unsigned long)moved, (unsigned long)_pending.count);
                restore(_pending, YES);
            } else if (moved || ++_settled >= 3) {
                _failed = moved;
                _pending = nil;
                logEvent(@"Done restoring; %lu windows missing or displaced", (unsigned long)_failed);
            }
        }
        if (_pending) return [self show:@"Checking window positions..."];
        _restoringOrigins = NO;
        // Nobody can see the desktops with all monitors away, so only macOS
        // moves windows there; keep the layout from before. With one monitor,
        // also keep it while windows are missing, so they're tried again.
        if (connected == self.pairs.count || (connected && !_failed)) _layout = snapshot(_pairs) ?: _layout;
        NSString *state = _ready ? @"Mirroring at original resolutions" :
            [NSString stringWithFormat:@"Keeping desktops · %u of %lu connected", connected, (unsigned long)_pairs.count];
        if (_failed) state = [NSString stringWithFormat:@"%@ · %lu %@ not restored",
            _ready ? @"Mirroring" : state, (unsigned long)_failed, _failed == 1 ? @"window" : @"windows"];
        return [self show:state];
    }
    [self hold];
    if (_attempts++ >= maxAttempts) {
        if (_established) return [self show:@"Couldn't arrange the screens; reconnect the monitors or choose Stop"];
        [self stop];
        return [self show:@"Layout failed; stopped. Reconnect and start again."];
    }
    CGError err = reconfigure(@"Arrangement", YES, ^CGError(CGDisplayConfigRef config) {
        BOOL addedMirror = NO;
        for (Pair *p in self.pairs) {
            Display source = p.desktop.displayID, monitor = [online[p.key] unsignedIntValue];
            CGError result = kCGErrorSuccess;
            if (monitor && CGDisplayMirrorsDisplay(monitor) != source) {
                // Until it mirrors this desktop, the monitor still occupies the desktop's place.
                if (addedMirror) continue;
                addedMirror = YES;
                logEvent(@"Mirroring display %u to desktop %u", monitor, source);
                result = CGConfigureDisplayMirrorOfDisplay(config, monitor, source);
            }
            if (!result) result = CGConfigureDisplayOrigin(config, source, p.bounds.origin.x, p.bounds.origin.y);
            if (result) return result;
        }
        // When the main monitor goes away, macOS can make another screen main and
        // move it to (0,0), where a desktop belongs. The desktops only fit once
        // that screen is back in its own place.
        for (NSString *key in self.otherOrigins) {
            Display other = [online[key] unsignedIntValue];
            if (!other || CGDisplayMirrorsDisplay(other)) continue;
            CGPoint origin = self.otherOrigins[key].pointValue;
            CGError result = CGConfigureDisplayOrigin(config, other, origin.x, origin.y);
            if (result) return result;
        }
        return kCGErrorSuccess;
    });
    [self show:err ? [NSString stringWithFormat:@"Display error %d; retrying", err] : @"Arranging screens..."];
}

- (void)openSettings:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"]];
}

- (void)endGate {
    [_gate invalidate];
    _gate = nil;
}

// Moving windows needs access to each app that owns them. macOS only shows its
// own prompt for apps the user already set to "Ask First" for KVMory, so the
// first grant happens in System Settings. Run the action once access appears.
- (void)whenAllowed:(NSArray<Pair *> *)pairs verb:(NSString *)verb run:(void (^)(void))action {
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    for (NSRunningApplication *app in windowOwners(pairs))
        if (app.bundleIdentifier) names[app.bundleIdentifier] = app.localizedName ?: app.bundleIdentifier;
    // Switching Spaces on the KVM screens presses buttons in Mission Control.
    if ([verb isEqual:@"Start"]) names[@"com.apple.dock"] = @"Dock";
    NSArray *ids = names.allKeys;
    if (!ids.count || controlAllowed(ids, NO)) return action();
    [NSApp activate];
    controlAllowed(ids, YES);
    _waiting = @"Waiting for permission";
    __block NSUInteger ticks = 0;
    __block BOOL explained = NO;
    _gate = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
        if (controlAllowed(ids, NO)) {
            [self endGate];
            return action();
        }
        if (promptOpen()) return;
        // Asking again is cheap (macOS dedupes it) and prompts for any app the
        // user has just set to "Ask First".
        if (++ticks % 3 == 0) controlAllowed(ids, YES);
        if (explained || ticks < 3) return;
        explained = YES;
        NSMutableArray *blocked = [NSMutableArray array];
        for (NSString *bundleID in ids)
            if (!controlAllowed(@[bundleID], NO)) [blocked addObject:names[bundleID]];
        [self explain:[blocked sortedArrayUsingSelector:@selector(localizedStandardCompare:)] verb:verb run:action];
    }];
    [self show:@""];
}

- (void)explain:(NSArray<NSString *> *)apps verb:(NSString *)verb run:(void (^)(void))action {
    NSString *lower = verb.lowercaseString;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Allow Accessibility access";
    alert.informativeText = [NSString stringWithFormat:
        @"KVMory needs access to %@ to restore windows or switch Spaces.\n\n"
        @"In Settings, click + and select KVMory under Recently Requested. Use Choose Apps to allow the apps "
        @"above, or Override System Protections to allow all apps.\n\n"
        @"KVMory will %@ automatically once allowed. Without access, some windows or Spaces may not be restored.",
        [apps componentsJoinedByString:@", "], lower];
    [alert addButtonWithTitle:@"Open Settings"];
    [alert addButtonWithTitle:[verb stringByAppendingString:@" Anyway"]];
    [alert addButtonWithTitle:@"Cancel"];
    [NSApp activate];
    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        _waiting = @"Waiting for permission in System Settings";
        [self openSettings:nil];
        return [self show:@""];
    }
    [self endGate];
    if (response == NSAlertSecondButtonReturn) return action();
    [self show:_pairs ? @"Still mirroring" : @"Not started"];
}

- (void)startFailed {
    _item.button.title = @"KVM !";
    _item.button.image = symbol(@"exclamationmark.triangle");
    _status.view = menuHeader(_status.title, NSColor.systemOrangeColor);
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"KVMory couldn't start";
    alert.informativeText = _status.title;
    [NSApp activate];
    [alert runModal];
}

- (void)toggle:(id)sender {
    if (_gate) {
        [self endGate];
        return [self show:_pairs ? @"Still mirroring" : @"Not started"];
    }
    if (_pairs) return [self whenAllowed:_pairs verb:@"Stop" run:^{ [self stop]; }];
    if (_setup || !selectedKeys().count) return [self chooseMonitors:nil];
    NSArray *pairs = [self screens];
    if (!pairs) return [self startFailed];
    [self whenAllowed:pairs verb:@"Start" run:^{
        [self show:@"Checking displays and windows..."];
        [self start];
        if (!self.pairs) [self startFailed];
    }];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action != @selector(chooseMonitors:)) return YES;
    item.toolTip = _pairs || _gate ? @"Stop KVMory before changing monitors." : nil;
    return !_pairs && !_gate;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _item.button.imagePosition = NSImageLeading;
    NSMenu *menu = [NSMenu new];
    _status = [menu addItemWithTitle:@"" action:NULL keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    _toggle = [menu addItemWithTitle:@"Start" action:@selector(toggle:) keyEquivalent:@""];
    _toggle.target = self;
    NSMenuItem *choose = [menu addItemWithTitle:@"Choose Monitors…" action:@selector(chooseMonitors:) keyEquivalent:@","];
    choose.target = self;
    choose.image = symbol(@"display.2");
    NSMenuItem *settings = [menu addItemWithTitle:@"Accessibility Settings…" action:@selector(openSettings:) keyEquivalent:@""];
    settings.target = self;
    settings.image = symbol(@"accessibility");
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Quit KVMory" action:@selector(terminate:) keyEquivalent:@"q"].image = symbol(@"power");
    _item.menu = menu;
    logEvent(@"Launched KVMory %@ (pid %d)",
        NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"], getpid());
    [self show:selectedKeys().count ? @"Ready" : @"Choose monitors first"];
    if (!selectedKeys().count) [self chooseMonitors:nil];
    NSTimer *timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
        if (self.pairs) self.spaces.dockAllowed = controlAllowed(@[@"com.apple.dock"], NO);
        [self sync];
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [self stop];
}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--check-layout")) {
            Pair *p = [Pair new];
            p.bounds = CGRectMake(-5355, -2160, 5120, 2160);
            p.pixels = p.bounds.size;
            if (![p matchesSize:p.bounds.size pixels:p.pixels] ||
                [p matchesSize:CGSizeMake(1920, 810) pixels:CGSizeMake(1920, 810)] ||
                [p matchesSize:CGSizeMake(2560, 1080) pixels:p.pixels] ||
                [p matchesSize:p.bounds.size pixels:CGSizeMake(2560, 1080)]) return 1;
            p.bounds = CGRectMake(-235, -1600, 2560, 1600);
            p.pixels = p.bounds.size;
            if (![p matchesSize:p.bounds.size pixels:p.pixels]) return 1;

            App *app = [App new];
            app.startedAt = [NSDate dateWithTimeIntervalSinceNow:-startTimeout - 1];
            if (![app startupExpired]) return 1;
            app.established = YES;
            if ([app startupExpired]) return 1;

            p.key = @"KVM";
            app.pairs = @[p];
            app.layout = @[[Placement new]];
            app.otherOrigins = @{@"Other": [NSValue valueWithPoint:NSMakePoint(2560, 0)]};
            NSDictionary *moved = @{@"Other": [NSValue valueWithPoint:NSZeroPoint]};
            app.screensOnline = [NSSet setWithObjects:p.key, @"Other", nil];
            [app noteOnlineScreens:app.screensOnline];
            if ([app otherScreensMoved:moved] || app.pending) return 1;
            [app noteOnlineScreens:[NSSet setWithObject:@"Other"]];
            if (![app otherScreensMoved:moved] || [app otherScreensMoved:app.otherOrigins] ||
                [app otherScreensMoved:@{}] || app.pending != app.layout) return 1;
            return 0;
        }
        [NSApplication sharedApplication];
        App *app = [App new];
        if (argc == 2 && !strcmp(argv[1], "--live-test")) {
            [app start];
            for (int i = 0; i < 12 && app.pairs; i++) {
                [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
                [app sync];
                if (app.ready && !app.pending) break;
            }
            BOOL passed = app.ready && !app.pending && !app.failed;
            BOOL stopped = [app stop];
            return passed && stopped ? 0 : 1;
        }
        NSApp.delegate = app;
        [NSApp run];
    }
    return 0;
}
