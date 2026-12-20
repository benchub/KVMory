// Switching Spaces on the KVM screens.
//
// The Dock switches the Space of the display under the pointer, which it finds
// with CGGetDisplaysWithPoint(point, 1, ...). WindowServer lists the main
// display first and the rest by display ID, so where a monitor mirrors a
// desktop it returns the monitor, whose ID is always lower. That monitor has
// no Spaces while it mirrors, and the Dock switches the built-in display
// instead. Only the Dock can switch Spaces, so KVMory takes Control-Left and
// Control-Right over these screens and presses the next Space on that screen
// in Mission Control.

extern void CoreDockSendNotification(CFStringRef notification, int unknown);
extern int CGSMainConnectionID(void);
extern CFArrayRef CGSCopyManagedDisplaySpaces(int connection);

static const CGKeyCode leftArrow = 123, rightArrow = 124;
static const NSTimeInterval missionControlTimeout = 1.5;

static id axValue(id element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, attribute, &value)) return nil;
    return CFBridgingRelease(value);
}

static CGRect axFrame(id element) {
    CGPoint origin = CGPointZero;
    CGSize size = CGSizeZero;
    id position = axValue(element, kAXPositionAttribute), extent = axValue(element, kAXSizeAttribute);
    if (!position || !extent) return CGRectNull;
    AXValueGetValue((__bridge AXValueRef)position, kAXValueTypeCGPoint, &origin);
    AXValueGetValue((__bridge AXValueRef)extent, kAXValueTypeCGSize, &size);
    return (CGRect){origin, size};
}

static void describeTree(id element, int depth, NSMutableString *out) {
    if (depth > 8) return;
    [out appendFormat:@"\n%*s%@ title=%@ desc=%@ id=%@ frame=%@", depth * 2, "",
        axValue(element, kAXRoleAttribute), axValue(element, kAXTitleAttribute),
        axValue(element, kAXDescriptionAttribute), axValue(element, kAXIdentifierAttribute),
        NSStringFromRect(axFrame(element))];
    for (id child in axValue(element, kAXChildrenAttribute)) describeTree(child, depth + 1, out);
}

// Mission Control shows each display's Spaces as buttons in a list at the top
// of that display, in the same order as macOS stores the Spaces.
static void findSpaceButtons(id element, CGRect screen, int depth, NSMutableArray *found) {
    if (depth > 8) return;
    NSArray *children = axValue(element, kAXChildrenAttribute);
    if ([axValue(element, kAXRoleAttribute) isEqual:(__bridge NSString *)kAXListRole]) {
        CGRect frame = axFrame(element);
        if (!CGRectIsNull(frame) && CGRectContainsPoint(screen, CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)))) {
            NSMutableArray *buttons = [NSMutableArray array];
            for (id child in children)
                if ([axValue(child, kAXRoleAttribute) isEqual:(__bridge NSString *)kAXButtonRole]) [buttons addObject:child];
            if (buttons.count) [found addObject:buttons];
        }
    }
    for (id child in children) findSpaceButtons(child, screen, depth + 1, found);
}

// Returns the display's Space IDs in order and the index of the current one.
static NSArray<NSNumber *> *spacesOf(NSString *display, NSUInteger *current) {
    NSArray *displays = CFBridgingRelease(CGSCopyManagedDisplaySpaces(CGSMainConnectionID()));
    for (NSDictionary *entry in displays) {
        if ([entry[@"Display Identifier"] caseInsensitiveCompare:display] != NSOrderedSame) continue;
        NSMutableArray *ids = [NSMutableArray array];
        for (NSDictionary *space in entry[@"Spaces"]) [ids addObject:space[@"ManagedSpaceID"]];
        *current = [ids indexOfObject:entry[@"Current Space"][@"ManagedSpaceID"]];
        return ids;
    }
    return nil;
}

@interface SpaceSwitcher : NSObject
@property(strong) NSArray<Pair *> *pairs;
@property(strong) NSMutableArray *taps, *sources;
@property BOOL switching, dockAllowed;
@property(strong) id observer;
@property(copy) NSString *builtInSpace;
- (void)enableTaps;
@end

static CGEventRef spaceKey(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context);

@implementation SpaceSwitcher
- (BOOL)startWithPairs:(NSArray<Pair *> *)pairs {
    _pairs = pairs;
    _switching = NO;
    _dockAllowed = controlAllowed(@[@"com.apple.dock"], NO);
    if (!_dockAllowed) logEvent(@"Spaces: no access to the Dock; leaving Control-arrow to macOS");
    if (_taps.count) return YES;
    _taps = [NSMutableArray array];
    _sources = [NSMutableArray array];
    // Keys typed arrive at the HID level; apps such as mouse utilities may post
    // the shortcut at the session level instead.
    for (NSNumber *location in @[@(kCGHIDEventTap), @(kCGSessionEventTap)]) {
        CFMachPortRef tap = CGEventTapCreate(location.unsignedIntValue, kCGHeadInsertEventTap,
            kCGEventTapOptionDefault, CGEventMaskBit(kCGEventKeyDown), spaceKey, (__bridge void *)self);
        if (!tap) {
            logEvent(@"Spaces: couldn't watch Control-arrow keys (tap %@)", location);
            continue;
        }
        CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, tap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        [_taps addObject:CFBridgingRelease(tap)];
        [_sources addObject:CFBridgingRelease(source)];
    }
    // Reports Space switches that reached the built-in display while the
    // pointer was on a KVM screen, i.e. ones KVMory didn't intercept.
    _builtInSpace = [self builtInSpaceID];
    _observer = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *note) {
        NSString *now = [self builtInSpaceID];
        CGEventRef probe = CGEventCreate(NULL);
        CGPoint point = CGEventGetLocation(probe);
        CFRelease(probe);
        if (now && self.builtInSpace && ![now isEqual:self.builtInSpace] && [self pairAt:point])
            logEvent(@"Spaces: built-in display switched %@ -> %@ with the pointer on a KVM screen; "
                     @"the trigger wasn't Control-arrow", self.builtInSpace, now);
        self.builtInSpace = now;
    }];
    return _taps.count > 0;
}

- (NSString *)builtInSpaceID {
    for (NSScreen *screen in NSScreen.screens) {
        Display id = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        if (!CGDisplayIsBuiltin(id)) continue;
        NSUInteger current = NSNotFound;
        NSArray *spaces = spacesOf(identity(id), &current);
        return current == NSNotFound ? nil : [spaces[current] description];
    }
    return nil;
}

- (void)enableTaps {
    for (id tap in _taps) CGEventTapEnable((__bridge CFMachPortRef)tap, true);
}

- (void)stop {
    _pairs = nil;
    _switching = NO;
    if (_observer) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:_observer];
    _observer = nil;
    for (id source in _sources) CFRunLoopRemoveSource(CFRunLoopGetMain(), (__bridge CFRunLoopSourceRef)source, kCFRunLoopCommonModes);
    for (id tap in _taps) CFMachPortInvalidate((__bridge CFMachPortRef)tap);
    _taps = _sources = nil;
}

- (Pair *)pairAt:(CGPoint)point {
    for (Pair *p in _pairs) {
        Display desktop = p.desktop.displayID;
        if (desktop && CGRectContainsPoint(CGDisplayBounds(desktop), point)) return p;
    }
    return nil;
}

// Each Start creates new pairs. A stale callback mustn't clear a new run's switch.
- (void)move:(int)step on:(Pair *)pair display:(Display)display {
    if (![_pairs containsObject:pair]) return;
    NSString *uuid = _dockAllowed && pair.desktop.displayID == display ? identity(display) : nil;
    NSUInteger current = NSNotFound;
    NSArray *spaces = uuid ? spacesOf(uuid, &current) : nil;
    NSInteger target = current == NSNotFound ? -1 : (NSInteger)current + step;
    if (target < 0 || target >= (NSInteger)spaces.count) {
        if (current == NSNotFound) logEvent(@"Spaces: can't read the Spaces of display %u", display);
        _switching = NO;
        return;
    }
    CoreDockSendNotification(CFSTR("com.apple.expose.awake"), 0);
    [self press:target of:spaces.count pair:pair display:display on:CGDisplayBounds(display) since:NSDate.date];
}

// Mission Control takes a moment to build its buttons.
- (void)press:(NSInteger)target of:(NSUInteger)count pair:(Pair *)pair display:(Display)display
           on:(CGRect)screen since:(NSDate *)start {
    if (![_pairs containsObject:pair]) return;
    BOOL moved = pair.desktop.displayID != display || !CGRectEqualToRect(CGDisplayBounds(display), screen);
    pid_t dock = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"]
        .firstObject.processIdentifier;
    id app = dock && !moved && _dockAllowed ? CFBridgingRelease(AXUIElementCreateApplication(dock)) : nil;
    NSMutableArray<NSArray *> *lists = [NSMutableArray array];
    if (app) findSpaceButtons(app, screen, 0, lists);
    for (NSArray *buttons in lists) {
        if (buttons.count != count) continue;
        AXError err = AXUIElementPerformAction((__bridge AXUIElementRef)buttons[target], kAXPressAction);
        if (err) logEvent(@"Spaces: pressing Space %ld failed (%d)", (long)target + 1, err);
        if (err == kAXErrorAPIDisabled) _dockAllowed = NO;
        _switching = NO;
        return;
    }
    if (!moved && _dockAllowed && start.timeIntervalSinceNow > -missionControlTimeout) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20), dispatch_get_main_queue(), ^{
            [self press:target of:count pair:pair display:display on:screen since:start];
        });
        return;
    }
    NSMutableString *tree = [NSMutableString string];
    if (app) describeTree(app, 0, tree);
    if (moved) logEvent(@"Spaces: display %u changed while Mission Control opened", display);
    else logEvent(@"Spaces: no list of %lu Spaces in Mission Control on %@. Dock: %@", (unsigned long)count,
        NSStringFromRect(screen), tree);
    CoreDockSendNotification(CFSTR("com.apple.expose.awake"), 0);
    _switching = NO;
}
@end

static CGEventRef spaceKey(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context) {
    (void)proxy;
    SpaceSwitcher *switcher = (__bridge SpaceSwitcher *)context;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        [switcher enableTaps];
        return event;
    }
    CGKeyCode key = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    CGEventFlags modifiers = CGEventGetFlags(event) &
        (kCGEventFlagMaskControl | kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift);
    if ((key != leftArrow && key != rightArrow) || modifiers != kCGEventFlagMaskControl) return event;
    Pair *pair = [switcher pairAt:CGEventGetLocation(event)];
    if (!pair || !switcher.dockAllowed) return event;
    if (!CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) && !switcher.switching) {
        pid_t sender = (pid_t)CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID);
        int step = key == leftArrow ? -1 : 1;
        Display display = pair.desktop.displayID;
        switcher.switching = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *app = [NSRunningApplication runningApplicationWithProcessIdentifier:sender].localizedName;
            logEvent(@"Spaces: Control-%@ from %@ (pid %d) on display %u", step < 0 ? @"Left" : @"Right",
                app ?: @"keyboard", sender, display);
            [switcher move:step on:pair display:display];
        });
    }
    return NULL;
}
