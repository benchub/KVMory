static NSImage *symbol(NSString *name) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
}

static NSTextField *label(NSString *text, NSRect frame, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.textColor = color;
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    field.frame = frame;
    return field;
}

static NSView *menuHeader(NSString *message, NSColor *light) {
    NSTextField *detail = [NSTextField wrappingLabelWithString:message];
    detail.font = [NSFont systemFontOfSize:12];
    detail.textColor = NSColor.secondaryLabelColor;
    detail.preferredMaxLayoutWidth = 218;
    CGFloat height = ceil(detail.fittingSize.height);
    NSView *header = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 290, height + 38)];
    NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    icon.frame = NSMakeRect(10, height - 5, 40, 40);
    [header addSubview:icon];
    [header addSubview:label(@"KVMory", NSMakeRect(56, height + 11, 100, 19), 14, NSFontWeightSemibold,
                            NSColor.labelColor)];
    NSImageView *dot = [NSImageView imageViewWithImage:symbol(@"circle.fill")];
    dot.contentTintColor = light;
    dot.frame = NSMakeRect(119, height + 16, 9, 9);
    [header addSubview:dot];
    detail.frame = NSMakeRect(56, 9, 218, height);
    [header addSubview:detail];
    return header;
}

// A continuous sunset across the screens, in the colors of the app icon.
static void drawSunset(NSRect frame) {
    NSGradient *sky = [[NSGradient alloc] initWithColors:@[
        [NSColor colorWithSRGBRed:1 green:.78 blue:.37 alpha:1],
        [NSColor colorWithSRGBRed:.95 green:.50 blue:.34 alpha:1],
        [NSColor colorWithSRGBRed:.48 green:.36 blue:.56 alpha:1],
        [NSColor colorWithSRGBRed:.15 green:.18 blue:.38 alpha:1]
    ]];
    [sky drawInRect:frame angle:90];
    CGFloat x = NSMinX(frame), y = NSMinY(frame), w = NSWidth(frame), h = NSHeight(frame);
    [[NSColor.whiteColor colorWithAlphaComponent:.6] setFill];
    const NSPoint stars[] = {{.06,.74}, {.19,.87}, {.24,.68}, {.41,.81}, {.63,.73}, {.78,.89}, {.94,.70}};
    for (NSUInteger i = 0; i < sizeof(stars)/sizeof(stars[0]); i++) {
        CGFloat d = i % 3 ? 1 : 1.6;
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + stars[i].x*w, y + stars[i].y*h, d, d)] fill];
    }
    CGFloat r = MIN(w, h) * .135;
    NSPoint sun = NSMakePoint(x + .855*w, y + .36*h);
    NSColor *gold = [NSColor colorWithSRGBRed:1 green:.81 blue:.42 alpha:1];
    NSGradient *glow = [[NSGradient alloc] initWithStartingColor:gold endingColor:[gold colorWithAlphaComponent:0]];
    [glow drawFromCenter:sun radius:0 toCenter:sun radius:3*r options:0];
    [[NSColor colorWithSRGBRed:1 green:.92 blue:.65 alpha:1] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(sun.x - r, sun.y - r, 2*r, 2*r)] fill];
    const CGFloat ridges[][17] = {
        {.38, .35, .26, .32, .40, .34, .24, .26, .19, .27, .29, .38, .31, .24, .21, .32, .39},
        {.22, .25, .33, .27, .23, .14, .17, .16, .24, .20, .12, .11, .08, .17, .13, .21, .26}
    };
    for (int i = 0; i < 2; i++) {
        NSBezierPath *ridge = [NSBezierPath bezierPath];
        [ridge moveToPoint:NSMakePoint(x, y)];
        for (int j = 0; j < 17; j++) [ridge lineToPoint:NSMakePoint(x + j*w/16, y + ridges[i][j]*h)];
        [ridge lineToPoint:NSMakePoint(x + w, y)];
        [[NSColor colorWithSRGBRed:.14 green:.12 blue:.26 alpha:i ? .84 : .43] setFill];
        [ridge fill];
    }
}

@interface MonitorMap : NSView
@property(copy) NSDictionary<NSString *, NSValue *> *screens;
@property(copy) NSArray<NSButton *> *boxes;
@property NSRect layoutBounds;
@property(strong) NSTextField *summary;
@end

@implementation MonitorMap
- (NSRect)screenFor:(NSButton *)box {
    NSRect screen = _screens[box.identifier].rectValue;
    if (NSIsEmptyRect(screen)) return NSZeroRect;
    NSRect area = NSInsetRect(self.bounds, 6, 6);
    CGFloat scale = MIN(NSWidth(area) / NSWidth(_layoutBounds), NSHeight(area) / NSHeight(_layoutBounds));
    // CoreGraphics measures down from the top, AppKit up from the bottom.
    NSRect rect = NSMakeRect(NSMidX(area) + (NSMinX(screen) - NSMidX(_layoutBounds)) * scale,
                             NSMidY(area) + (NSMidY(_layoutBounds) - NSMaxY(screen)) * scale,
                             NSWidth(screen) * scale, NSHeight(screen) * scale);
    return NSInsetRect(NSIntegralRect(rect), 4, 4);
}

- (void)drawRect:(NSRect)dirty {
    NSRect panorama = NSZeroRect;
    for (NSButton *box in _boxes) panorama = NSUnionRect(panorama, [self screenFor:box]);
    for (NSButton *box in _boxes) {
        NSRect rect = [self screenFor:box];
        if (NSIsEmptyRect(rect)) continue;
        BOOL selected = box.state == NSControlStateValueOn;
        NSBezierPath *bezel = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, -1, -1) xRadius:8 yRadius:8];
        [NSGraphicsContext saveGraphicsState];
        NSShadow *shadow = [NSShadow new];
        shadow.shadowBlurRadius = 5;
        shadow.shadowOffset = NSMakeSize(0, -2);
        shadow.shadowColor = [NSColor.blackColor colorWithAlphaComponent:.22];
        [shadow set];
        [(selected ? NSColor.controlAccentColor : NSColor.darkGrayColor) setFill];
        [bezel fill];
        [NSGraphicsContext restoreGraphicsState];
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 2, 2) xRadius:5 yRadius:5] addClip];
        drawSunset(panorama);
        if (!selected) {
            [[NSColor.windowBackgroundColor colorWithAlphaComponent:.23] setFill];
            NSRectFillUsingOperation(rect, NSCompositingOperationSourceOver);
        }
        NSPoint center = NSMakePoint(NSMidX(rect), NSMidY(rect));
        [[NSColor.blackColor colorWithAlphaComponent:.55] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - 12, center.y - 12, 24, 24)] fill];
        NSDictionary *style = @{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                                NSForegroundColorAttributeName: NSColor.whiteColor};
        NSString *number = @(box.tag).stringValue;
        NSSize size = [number sizeWithAttributes:style];
        [number drawAtPoint:NSMakePoint(center.x - size.width/2, center.y - size.height/2) withAttributes:style];
        [NSGraphicsContext restoreGraphicsState];
    }
}

- (void)resetCursorRects {
    for (NSButton *box in _boxes)
        if (_screens[box.identifier]) [self addCursorRect:[self screenFor:box] cursor:NSCursor.pointingHandCursor];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSButton *box in _boxes)
        if (NSPointInRect(point, [self screenFor:box])) return [box performClick:self];
}

- (void)selectionChanged:(id)sender {
    NSUInteger count = 0;
    for (NSButton *box in _boxes) if (box.state == NSControlStateValueOn) count++;
    _summary.stringValue = [NSString stringWithFormat:@"%lu selected", (unsigned long)count];
    self.needsDisplay = YES;
}
@end

@interface MonitorRow : NSView
@property(strong) NSButton *box;
@end

@implementation MonitorRow
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return hit && hit != _box ? self : hit;
}
- (void)mouseDown:(NSEvent *)event { [_box performClick:self]; }
@end

static NSWindow *monitorWindow(MonitorMap *map, NSDictionary *names, NSDictionary *details, id target) {
    CGFloat width = 460, rowHeight = 56, listWidth = width - 48;
    CGFloat rowsHeight = map.boxes.count * rowHeight, listHeight = MIN(rowsHeight, 4 * rowHeight);
    CGFloat headerHeight = map.screens.count ? 242 : 168;
    CGFloat height = headerHeight + listHeight + 68;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"KVMory Monitors";
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarAppearsTransparent = YES;
    window.releasedWhenClosed = NO;
    NSView *content = window.contentView;
    CGFloat top = listHeight + 68;
    map.frame = NSMakeRect(24, top + 70, listWidth, map.screens.count ? 144 : 0);
    [content addSubview:map];
    if (!map.screens.count) {
        NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
        icon.frame = NSMakeRect((width - 64)/2, top + 73, 64, 64);
        [content addSubview:icon];
    }
    NSTextField *title = label(map.screens.count ? @"Which monitors use your KVM?" : @"No external monitors connected",
        NSMakeRect(10, top + 40, width - 20, 26), 20, NSFontWeightSemibold, NSColor.labelColor);
    title.alignment = NSTextAlignmentCenter;
    [content addSubview:title];
    NSString *hint = map.screens.count ? @"Keep their windows in place when you switch away." :
        (map.boxes.count ? @"Your saved monitors are listed below." : @"Connect a monitor, then reopen Choose Monitors.");
    NSTextField *intro = label(hint, NSMakeRect(10, top + 18, width - 20, 18), 13, NSFontWeightRegular, NSColor.secondaryLabelColor);
    intro.alignment = NSTextAlignmentCenter;
    [content addSubview:intro];

    if (map.boxes.count) {
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(24, 68, listWidth, listHeight)];
        scroll.hasVerticalScroller = rowsHeight > listHeight;
        scroll.autohidesScrollers = YES;
        scroll.backgroundColor = NSColor.controlBackgroundColor;
        scroll.wantsLayer = YES;
        scroll.layer.cornerRadius = 12;
        scroll.layer.masksToBounds = YES;
        [content addSubview:scroll];
        CGFloat w = scroll.contentSize.width;
        NSView *rows = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, rowsHeight)];
        for (NSButton *box in map.boxes) {
            NSString *key = box.identifier, *name = names[key] ?: key;
            MonitorRow *row = [[MonitorRow alloc] initWithFrame:NSMakeRect(0, rowsHeight - box.tag * rowHeight, w, rowHeight)];
            row.box = box;
            [rows addSubview:row];
            NSImageView *index = [NSImageView imageViewWithImage:symbol([NSString stringWithFormat:@"%ld.circle.fill", (long)box.tag])];
            index.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:21 weight:NSFontWeightRegular];
            index.contentTintColor = NSColor.secondaryLabelColor;
            index.frame = NSMakeRect(12, 14, 28, 28);
            [row addSubview:index];
            [row addSubview:label(name, NSMakeRect(48, 28, w - 93, 18), 13, NSFontWeightMedium, NSColor.labelColor)];
            [row addSubview:label(details[key], NSMakeRect(48, 10, w - 93, 16), 12, NSFontWeightRegular, NSColor.secondaryLabelColor)];
            box.frame = NSMakeRect(w - 34, 17, 22, 22);
            box.accessibilityLabel = [NSString stringWithFormat:@"Monitor %ld, %@", (long)box.tag, name];
            box.accessibilityHelp = details[key];
            [row addSubview:box];
            if (box.tag > 1) {
                NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(48, rowHeight - 1, w - 48, 1)];
                line.boxType = NSBoxSeparator;
                [row addSubview:line];
            }
        }
        scroll.documentView = rows;
        [rows scrollPoint:NSMakePoint(0, rowsHeight - listHeight)];
        map.summary = label(@"", NSMakeRect(24, 24, 160, 18), 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
        [content addSubview:map.summary];
        [map selectionChanged:nil];
        NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:window action:@selector(performClose:)];
        cancel.keyEquivalent = @"\e";
        cancel.frame = NSMakeRect(width - 194, 16, 80, 32);
        [content addSubview:cancel];
    }
    NSButton *save = [NSButton buttonWithTitle:map.boxes.count ? @"Save" : @"Done"
        target:map.boxes.count ? target : window action:map.boxes.count ? @selector(saveMonitors:) : @selector(performClose:)];
    save.keyEquivalent = @"\r";
    save.frame = NSMakeRect(width - 104, 16, 80, 32);
    [content addSubview:save];
    return window;
}
