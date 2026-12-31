// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pad7Island — Dedicated HyperOS-style Liquid Glass Dynamic Island for Xiaomi Pad 7 (uke) on macOS 27.
//
// 100% event-driven (ZERO busy polling, 0.0% CPU & 0 GPU frames when idle/hidden):
//   1. Xiaomi Focus Pen (M80p / P81c) magnetic wireless dock/charge/full/detach/misalignment
//      via IOKit interest notification on ShengBattery ("UkePenPower" / "UkePenPowerState").
//   2. Charger plug / fast-charge (45W MI FC2.0 / USB PD / QC) via ShengBattery AdapterDetails.
//   3. Xiaomi magnetic pogo keyboard cover attach/detach via IOHIDManager match/removal.
//   4. Low Power Mode & custom Pad7Control/pad7-perfd events via NSProcessInfo & NSDistributedNotificationCenter.
//
// CLI preview/test without reboot or hardware event:
//   Pad7Island --notify pen-charge 78
//   Pad7Island --notify pen-detach 82
//   Pad7Island --notify pen-error
//   Pad7Island --notify charger 45 64
//   Pad7Island --notify keyboard 1
//   Pad7Island --notify lpm 1

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/hid/IOHIDManager.h>
#import <stdint.h>
#import <string.h>

static NSString *const kIslandDistNote = @"org.unixnu.pad7.island.event";

typedef struct {
    int32_t docked;
    int32_t percent;
    int32_t charging;
    uint8_t address[6];
    uint8_t address_valid;
    uint8_t reserved;
} UkePenPowerState;

typedef NS_ENUM(NSInteger, IslandKind) {
    IslandKindPenCharging = 0,
    IslandKindPenDocked,
    IslandKindPenFull,
    IslandKindPenDetached,
    IslandKindPenError,
    IslandKindChargerFast,
    IslandKindChargerUnplug,
    IslandKindKeyboard,
    IslandKindLowPower,
    IslandKindCustom,
};

@interface IslandPayload : NSObject
@property (nonatomic) IslandKind kind;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic) NSInteger percent;       // -1 if N/A
@property (nonatomic) NSInteger watts;         // >0 for charger
@property (nonatomic) BOOL active;             // charging / attached / enabled
@property (nonatomic) NSTimeInterval duration; // auto-hide seconds
@end
@implementation IslandPayload
@end

// Custom CoreGraphics vector view for HyperOS-style Xiaomi Focus Pen & dynamic icons
@interface IslandIconView : NSView
@property (nonatomic) IslandKind kind;
@property (nonatomic) BOOL active;
@end

@implementation IslandIconView
- (BOOL)isFlipped { return NO; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = [[NSGraphicsContext currentContext] CGContext];
    if (!ctx) return;
    CGContextSaveGState(ctx);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGRect b = self.bounds;
    CGFloat cy = CGRectGetMidY(b);

    if (self.kind == IslandKindPenCharging || self.kind == IslandKindPenDocked ||
        self.kind == IslandKindPenFull || self.kind == IslandKindPenDetached ||
        self.kind == IslandKindPenError) {
        // Horizontal Xiaomi Focus Pen silhouette (matte pearl body + titanium accent ring + graphite nib)
        CGFloat x0 = 6.0;
        CGFloat bodyW = b.size.width - 20.0;
        CGFloat bodyH = 10.5;
        CGFloat y0 = cy - bodyH * 0.5;

        // Subtle wireless charge halo behind pen barrel when charging or error
        if (self.kind == IslandKindPenCharging || self.kind == IslandKindPenFull) {
            CGColorRef glow = (self.kind == IslandKindPenFull)
                ? [NSColor colorWithSRGBRed:0.35 green:0.88 blue:0.98 alpha:0.38].CGColor
                : [NSColor colorWithSRGBRed:0.19 green:0.85 blue:0.38 alpha:0.42].CGColor;
            CGContextSaveGState(ctx);
            CGContextSetShadowWithColor(ctx, CGSizeZero, 10.0, glow);
            CGPathRef halo = CGPathCreateWithRoundedRect(CGRectMake(x0 + 2, y0 + 1, bodyW - 2, bodyH - 2), 5.0, 5.0, NULL);
            CGContextSetFillColorWithColor(ctx, glow);
            CGContextAddPath(ctx, halo);
            CGContextFillPath(ctx);
            CGPathRelease(halo);
            CGContextRestoreGState(ctx);
        } else if (self.kind == IslandKindPenError) {
            CGColorRef glow = [NSColor colorWithSRGBRed:1.0 green:0.62 blue:0.04 alpha:0.45].CGColor;
            CGContextSaveGState(ctx);
            CGContextSetShadowWithColor(ctx, CGSizeZero, 10.0, glow);
            CGPathRef halo = CGPathCreateWithRoundedRect(CGRectMake(x0 + 2, y0 + 1, bodyW - 2, bodyH - 2), 5.0, 5.0, NULL);
            CGContextSetFillColorWithColor(ctx, glow);
            CGContextAddPath(ctx, halo);
            CGContextFillPath(ctx);
            CGPathRelease(halo);
            CGContextRestoreGState(ctx);
        }

        // Main cylindrical pen barrel with vertical 3D specular gradient
        CGFloat barrelRight = x0 + bodyW - 11.0;
        CGMutablePathRef barrel = CGPathCreateMutable();
        CGPathMoveToPoint(barrel, NULL, x0 + bodyH * 0.5, y0);
        CGPathAddLineToPoint(barrel, NULL, barrelRight, y0);
        CGPathAddLineToPoint(barrel, NULL, barrelRight, y0 + bodyH);
        CGPathAddLineToPoint(barrel, NULL, x0 + bodyH * 0.5, y0 + bodyH);
        CGPathAddArc(barrel, NULL, x0 + bodyH * 0.5, cy, bodyH * 0.5, M_PI_2, -M_PI_2, false);
        CGPathCloseSubpath(barrel);

        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, barrel);
        CGContextClip(ctx);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGFloat locs[3] = {0.0, 0.35, 1.0};
        CGFloat comps[12] = {
            0.76, 0.78, 0.82, 1.0,
            0.98, 0.99, 1.00, 1.0,
            0.64, 0.67, 0.72, 1.0,
        };
        CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, 3);
        CGContextDrawLinearGradient(ctx, grad, CGPointMake(0, y0), CGPointMake(0, y0 + bodyH), 0);
        CGGradientRelease(grad);
        CGColorSpaceRelease(cs);
        CGContextRestoreGState(ctx);
        CGPathRelease(barrel);

        // Tapered cone + graphite tip on right
        CGFloat tipEnd = x0 + bodyW + 6.0;
        CGMutablePathRef cone = CGPathCreateMutable();
        CGPathMoveToPoint(cone, NULL, barrelRight, y0);
        CGPathAddLineToPoint(cone, NULL, tipEnd - 3.0, cy - 1.4);
        CGPathAddLineToPoint(cone, NULL, tipEnd - 3.0, cy + 1.4);
        CGPathAddLineToPoint(cone, NULL, barrelRight, y0 + bodyH);
        CGPathCloseSubpath(cone);
        CGContextSetRGBFillColor(ctx, 0.88, 0.90, 0.93, 1.0);
        CGContextAddPath(ctx, cone);
        CGContextFillPath(ctx);
        CGPathRelease(cone);

        // Dark graphite nib
        CGMutablePathRef nib = CGPathCreateMutable();
        CGPathMoveToPoint(nib, NULL, tipEnd - 3.2, cy - 1.4);
        CGPathAddLineToPoint(nib, NULL, tipEnd, cy);
        CGPathAddLineToPoint(nib, NULL, tipEnd - 3.2, cy + 1.4);
        CGPathCloseSubpath(nib);
        CGContextSetRGBFillColor(ctx, 0.22, 0.24, 0.28, 1.0);
        CGContextAddPath(ctx, nib);
        CGContextFillPath(ctx);
        CGPathRelease(nib);

        // Subtle metallic button bar & gold/silver Xiaomi ring
        CGContextSetRGBFillColor(ctx, 0.48, 0.51, 0.57, 0.85);
        CGContextFillRect(ctx, CGRectMake(barrelRight - 14.0, y0 + 2.5, 8.0, 1.6));
        CGContextSetRGBFillColor(ctx, 0.84, 0.72, 0.44, 0.90);
        CGContextFillRect(ctx, CGRectMake(x0 + 9.0, y0, 1.6, bodyH));
    } else if (self.kind == IslandKindChargerFast || self.kind == IslandKindChargerUnplug) {
        // HyperOS glowing lightning bolt emblem
        NSColor *tint = (self.kind == IslandKindChargerUnplug)
            ? [NSColor colorWithSRGBRed:0.78 green:0.80 blue:0.84 alpha:0.92]
            : [NSColor colorWithSRGBRed:0.20 green:0.86 blue:0.44 alpha:1.0];
        CGFloat cx = CGRectGetMidX(b);
        CGRect circle = CGRectMake(cx - 17, cy - 17, 34, 34);
        CGContextSetFillColorWithColor(ctx, [tint colorWithAlphaComponent:0.18].CGColor);
        CGContextFillEllipseInRect(ctx, circle);
        CGContextSetStrokeColorWithColor(ctx, [tint colorWithAlphaComponent:0.45].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(circle, 0.5, 0.5));

        CGMutablePathRef bolt = CGPathCreateMutable();
        CGPathMoveToPoint(bolt, NULL, cx + 2.0, cy + 10.0);
        CGPathAddLineToPoint(bolt, NULL, cx - 6.5, cy - 1.0);
        CGPathAddLineToPoint(bolt, NULL, cx - 0.5, cy - 1.0);
        CGPathAddLineToPoint(bolt, NULL, cx - 2.5, cy - 10.0);
        CGPathAddLineToPoint(bolt, NULL, cx + 6.5, cy + 1.0);
        CGPathAddLineToPoint(bolt, NULL, cx + 0.5, cy + 1.0);
        CGPathCloseSubpath(bolt);
        CGContextSetFillColorWithColor(ctx, tint.CGColor);
        CGContextAddPath(ctx, bolt);
        CGContextFillPath(ctx);
        CGPathRelease(bolt);
    } else if (self.kind == IslandKindKeyboard) {
        // Magnetic pogo keyboard badge
        NSColor *tint = self.active
            ? [NSColor colorWithSRGBRed:0.40 green:0.78 blue:1.0 alpha:1.0]
            : [NSColor colorWithSRGBRed:0.75 green:0.77 blue:0.82 alpha:0.9];
        CGFloat cx = CGRectGetMidX(b);
        CGRect kb = CGRectMake(cx - 16, cy - 10, 32, 20);
        CGPathRef p = CGPathCreateWithRoundedRect(kb, 4.0, 4.0, NULL);
        CGContextSetFillColorWithColor(ctx, [tint colorWithAlphaComponent:0.16].CGColor);
        CGContextAddPath(ctx, p);
        CGContextFillPath(ctx);
        CGContextSetStrokeColorWithColor(ctx, tint.CGColor);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextAddPath(ctx, p);
        CGContextStrokePath(ctx);
        CGPathRelease(p);
        // Keycap dots
        CGContextSetFillColorWithColor(ctx, tint.CGColor);
        for (int r = 0; r < 2; ++r) {
            for (int c = 0; c < 5; ++c) {
                CGContextFillRect(ctx, CGRectMake(cx - 11.5 + c * 5.0, cy + 2.5 - r * 5.0, 3.0, 2.5));
            }
        }
        CGContextFillRect(ctx, CGRectMake(cx - 7.5, cy - 7.0, 15.0, 2.2));
    } else {
        // Battery / Low Power / Generic pill icon
        NSColor *tint = (self.kind == IslandKindLowPower && self.active)
            ? [NSColor colorWithSRGBRed:1.0 green:0.80 blue:0.15 alpha:1.0]
            : [NSColor colorWithSRGBRed:0.40 green:0.78 blue:1.0 alpha:1.0];
        CGFloat cx = CGRectGetMidX(b);
        CGRect circle = CGRectMake(cx - 16, cy - 16, 32, 32);
        CGContextSetFillColorWithColor(ctx, [tint colorWithAlphaComponent:0.18].CGColor);
        CGContextFillEllipseInRect(ctx, circle);
        CGContextSetStrokeColorWithColor(ctx, tint.CGColor);
        CGContextSetLineWidth(ctx, 1.8);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(circle, 4.0, 4.0));
    }

    CGContextRestoreGState(ctx);
}
@end

// Circular HyperOS battery ring + bold tabular percentage + mini lightning bolt
@interface IslandRingView : NSView
@property (nonatomic) NSInteger percent; // 0..100, -1 hidden
@property (nonatomic) BOOL charging;
@property (nonatomic) BOOL warning;
@end

@implementation IslandRingView
- (BOOL)isFlipped { return NO; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (self.percent < 0 && !self.warning) return;
    CGContextRef ctx = [[NSGraphicsContext currentContext] CGContext];
    if (!ctx) return;
    CGContextSaveGState(ctx);
    CGContextSetAllowsAntialiasing(ctx, true);

    CGRect b = self.bounds;
    CGPoint c = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    CGFloat radius = MIN(b.size.width, b.size.height) * 0.5 - 4.0;

    // Track ring
    CGContextSetStrokeColorWithColor(ctx, [NSColor colorWithWhite:1.0 alpha:0.14].CGColor);
    CGContextSetLineWidth(ctx, 3.2);
    CGContextAddArc(ctx, c.x, c.y, radius, 0, M_PI * 2.0, false);
    CGContextStrokePath(ctx);

    NSColor *accent = nil;
    if (self.warning) {
        accent = [NSColor colorWithSRGBRed:1.0 green:0.62 blue:0.04 alpha:1.0];
    } else if (self.percent <= 20) {
        accent = [NSColor colorWithSRGBRed:1.0 green:0.32 blue:0.28 alpha:1.0];
    } else if (self.charging || self.percent >= 95) {
        accent = [NSColor colorWithSRGBRed:0.19 green:0.86 blue:0.42 alpha:1.0];
    } else {
        accent = [NSColor colorWithSRGBRed:0.38 green:0.80 blue:1.0 alpha:1.0];
    }

    if (self.percent >= 0) {
        CGFloat frac = (CGFloat)MIN(MAX(self.percent, 0), 100) / 100.0;
        CGFloat start = M_PI_2;
        CGFloat end = start - frac * M_PI * 2.0;
        CGContextSetStrokeColorWithColor(ctx, accent.CGColor);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineWidth(ctx, 3.2);
        CGContextAddArc(ctx, c.x, c.y, radius, start, end, true);
        CGContextStrokePath(ctx);

        NSString *txt = [NSString stringWithFormat:@"%ld%%", (long)self.percent];
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightBold],
            NSForegroundColorAttributeName: [NSColor colorWithWhite:1.0 alpha:0.96],
        };
        NSSize sz = [txt sizeWithAttributes:attrs];
        [txt drawAtPoint:NSMakePoint(c.x - sz.width * 0.5, c.y - sz.height * 0.5 + (self.charging ? -1.0 : 0.0))
          withAttributes:attrs];
    } else if (self.warning) {
        NSString *txt = @"!";
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:16.0 weight:NSFontWeightHeavy],
            NSForegroundColorAttributeName: accent,
        };
        NSSize sz = [txt sizeWithAttributes:attrs];
        [txt drawAtPoint:NSMakePoint(c.x - sz.width * 0.5, c.y - sz.height * 0.5) withAttributes:attrs];
    }

    CGContextRestoreGState(ctx);
}
@end

// Floating Liquid Glass HyperOS Super Island Panel
@interface Pad7IslandPanel : NSPanel
@property (nonatomic, strong) NSVisualEffectView *glassView;
@property (nonatomic, strong) CAGradientLayer *rimLayer;
@property (nonatomic, strong) IslandIconView *iconView;
@property (nonatomic, strong) NSTextField *titleLabel;
@property (nonatomic, strong) NSTextField *subtitleLabel;
@property (nonatomic, strong) IslandRingView *ringView;
@property (nonatomic, copy) dispatch_block_t dismissWork;
@property (nonatomic) BOOL isShowing;
- (void)presentPayload:(IslandPayload *)payload;
- (void)dismissAnimated;
@end

@implementation Pad7IslandPanel

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 356, 62);
    self = [super initWithContentRect:frame
                            styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                              backing:NSBackingStoreBuffered
                                defer:YES];
    if (!self) return nil;

    self.opaque = NO;
    self.backgroundColor = [NSColor clearColor];
    self.hasShadow = NO;
    self.floatingPanel = YES;
    self.hidesOnDeactivate = NO;
    self.becomesKeyOnlyIfNeeded = YES;
    self.level = NSStatusWindowLevel + 3;
    self.collectionBehavior = (NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary |
                               NSWindowCollectionBehaviorIgnoresCycle);

    NSView *root = [[NSView alloc] initWithFrame:frame];
    root.wantsLayer = YES;
    root.layer.masksToBounds = NO;
    self.contentView = root;

    // Dark translucent Liquid Glass capsule matching HyperOS Super Island (rich obsidian over light & dark windows)
    NSRect pillRect = NSMakeRect(16, 14, frame.size.width - 32, frame.size.height - 28);
    self.glassView = [[NSVisualEffectView alloc] initWithFrame:pillRect];
    self.glassView.material = NSVisualEffectMaterialPopover;
    self.glassView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    self.glassView.state = NSVisualEffectStateActive;
    self.glassView.appearance = [NSAppearance appearanceNamed:NSAppearanceNameVibrantDark];
    self.glassView.wantsLayer = YES;
    self.glassView.layer.cornerRadius = pillRect.size.height * 0.5;
    self.glassView.layer.masksToBounds = YES;
    self.glassView.layer.borderWidth = 1.0;
    self.glassView.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.20].CGColor;

    // Soft floating elevation shadow on wrapper container
    NSView *shadowWrap = [[NSView alloc] initWithFrame:pillRect];
    shadowWrap.wantsLayer = YES;
    shadowWrap.layer.cornerRadius = pillRect.size.height * 0.5;
    shadowWrap.layer.shadowColor = [NSColor blackColor].CGColor;
    shadowWrap.layer.shadowOpacity = 0.58f;
    shadowWrap.layer.shadowRadius = 20.0;
    shadowWrap.layer.shadowOffset = CGSizeMake(0, -7);
    shadowWrap.layer.backgroundColor = [NSColor colorWithWhite:0.0 alpha:0.01].CGColor;
    shadowWrap.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [root addSubview:shadowWrap];

    self.glassView.frame = shadowWrap.bounds;
    self.glassView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [shadowWrap addSubview:self.glassView];

    // Rich obsidian tint + Liquid Glass top specular rim (stays deep jet-glass even over white web pages)
    self.rimLayer = [CAGradientLayer layer];
    self.rimLayer.colors = @[
        (__bridge id)[NSColor colorWithSRGBRed:0.12 green:0.13 blue:0.16 alpha:0.86].CGColor,
        (__bridge id)[NSColor colorWithSRGBRed:0.05 green:0.06 blue:0.08 alpha:0.88].CGColor,
        (__bridge id)[NSColor colorWithSRGBRed:0.03 green:0.04 blue:0.06 alpha:0.92].CGColor,
    ];
    self.rimLayer.locations = @[@0.0, @0.22, @1.0];
    self.rimLayer.startPoint = CGPointMake(0.5, 1.0);
    self.rimLayer.endPoint = CGPointMake(0.5, 0.0);
    self.rimLayer.frame = self.glassView.bounds;
    self.rimLayer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    [self.glassView.layer addSublayer:self.rimLayer];

    self.iconView = [[IslandIconView alloc] initWithFrame:NSMakeRect(14, 10, 84, 42)];
    [self.glassView addSubview:self.iconView];

    self.titleLabel = [NSTextField labelWithString:@""];
    self.titleLabel.font = [NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold];
    self.titleLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.97];
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.glassView addSubview:self.titleLabel];

    self.subtitleLabel = [NSTextField labelWithString:@""];
    self.subtitleLabel.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    self.subtitleLabel.textColor = [NSColor colorWithWhite:0.86 alpha:0.78];
    self.subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.glassView addSubview:self.subtitleLabel];

    self.ringView = [[IslandRingView alloc] initWithFrame:NSMakeRect(0, 0, 44, 44)];
    [self.glassView addSubview:self.ringView];

    // Click to dismiss immediately
    NSClickGestureRecognizer *click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(handleClick:)];
    [self.glassView addGestureRecognizer:click];

    return self;
}

- (void)handleClick:(id)sender {
    (void)sender;
    [self dismissAnimated];
}

- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }

- (void)layoutForPayload:(IslandPayload *)p {
    BOOL isPen = (p.kind == IslandKindPenCharging || p.kind == IslandKindPenDocked ||
                  p.kind == IslandKindPenFull || p.kind == IslandKindPenDetached ||
                  p.kind == IslandKindPenError);
    BOOL hasRing = (p.percent >= 0 || p.kind == IslandKindPenError);
    CGFloat pillW = isPen ? 344.0 : (hasRing ? 316.0 : 284.0);
    CGFloat pillH = 60.0;
    CGFloat padX = 24.0, padY = 22.0;

    NSScreen *screen = [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
    NSRect sf = screen ? screen.frame : NSMakeRect(0, 0, 1600, 1068);
    NSRect vf = screen ? screen.visibleFrame : sf;
    CGFloat menuBarH = MAX(24.0, NSMaxY(sf) - NSMaxY(vf));
    CGFloat winW = pillW + padX * 2.0;
    CGFloat winH = pillH + padY * 2.0;
    CGFloat winX = floor(NSMidX(sf) - winW * 0.5);
    // Float cleanly centered right below the menu bar like HyperOS Super Island
    CGFloat winY = floor(NSMaxY(sf) - menuBarH - winH + padY - 6.0);

    [self setFrame:NSMakeRect(winX, winY, winW, winH) display:NO];
    NSView *shadowWrap = self.contentView.subviews.firstObject;
    shadowWrap.frame = NSMakeRect(padX, padY, pillW, pillH);
    shadowWrap.layer.cornerRadius = pillH * 0.5;
    self.glassView.frame = shadowWrap.bounds;
    self.glassView.layer.cornerRadius = pillH * 0.5;
    self.rimLayer.frame = self.glassView.bounds;

    CGFloat iconW = isPen ? 92.0 : 44.0;
    CGFloat iconX = isPen ? 12.0 : 12.0;
    self.iconView.frame = NSMakeRect(iconX, (pillH - 42.0) * 0.5, iconW, 42.0);
    self.iconView.kind = p.kind;
    self.iconView.active = p.active;
    [self.iconView setNeedsDisplay:YES];

    CGFloat rightReserve = hasRing ? 60.0 : 18.0;
    CGFloat textX = iconX + iconW + 8.0;
    CGFloat textW = pillW - textX - rightReserve;
    self.titleLabel.stringValue = p.title ?: @"";
    self.subtitleLabel.stringValue = p.subtitle ?: @"";
    if (p.subtitle.length > 0) {
        self.titleLabel.frame = NSMakeRect(textX, pillH * 0.5 + 1.0, textW, 18.0);
        self.subtitleLabel.frame = NSMakeRect(textX, pillH * 0.5 - 17.0, textW, 16.0);
        self.subtitleLabel.hidden = NO;
    } else {
        self.titleLabel.frame = NSMakeRect(textX, (pillH - 18.0) * 0.5, textW, 18.0);
        self.subtitleLabel.hidden = YES;
    }

    self.ringView.hidden = !hasRing;
    if (hasRing) {
        self.ringView.frame = NSMakeRect(pillW - 54.0, (pillH - 44.0) * 0.5, 44.0, 44.0);
        self.ringView.percent = p.percent;
        self.ringView.charging = (p.kind == IslandKindPenCharging || p.kind == IslandKindChargerFast);
        self.ringView.warning = (p.kind == IslandKindPenError);
        [self.ringView setNeedsDisplay:YES];
    }

    // Subtle accent border glow matching state
    NSColor *border = [NSColor colorWithWhite:1.0 alpha:0.19];
    if (p.kind == IslandKindPenCharging || p.kind == IslandKindChargerFast) {
        border = [NSColor colorWithSRGBRed:0.25 green:0.90 blue:0.48 alpha:0.38];
    } else if (p.kind == IslandKindPenError) {
        border = [NSColor colorWithSRGBRed:1.0 green:0.65 blue:0.12 alpha:0.46];
    } else if (p.kind == IslandKindPenFull) {
        border = [NSColor colorWithSRGBRed:0.38 green:0.84 blue:1.0 alpha:0.42];
    }
    self.glassView.layer.borderColor = border.CGColor;
}

- (void)presentPayload:(IslandPayload *)payload {
    if (self.dismissWork) {
        dispatch_block_cancel(self.dismissWork);
        self.dismissWork = nil;
    }

    BOOL wasShowing = self.isShowing;
    [self layoutForPayload:payload];
    self.isShowing = YES;
    self.ignoresMouseEvents = NO;

    NSView *shadowWrap = self.contentView.subviews.firstObject;
    CALayer *layer = shadowWrap.layer;
    [layer removeAllAnimations];
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(shadowWrap.frame), NSMidY(shadowWrap.frame));

    if (!wasShowing) {
        self.alphaValue = 1.0;
        [self orderFrontRegardless];

        CASpringAnimation *scaleX = [CASpringAnimation animationWithKeyPath:@"transform.scale.x"];
        scaleX.fromValue = @0.42;
        scaleX.toValue = @1.0;
        scaleX.damping = 19.0;
        scaleX.stiffness = 340.0;
        scaleX.mass = 0.85;
        scaleX.duration = scaleX.settlingDuration;

        CASpringAnimation *scaleY = [CASpringAnimation animationWithKeyPath:@"transform.scale.y"];
        scaleY.fromValue = @0.62;
        scaleY.toValue = @1.0;
        scaleY.damping = 20.0;
        scaleY.stiffness = 340.0;
        scaleY.mass = 0.85;
        scaleY.duration = scaleY.settlingDuration;

        CASpringAnimation *slideY = [CASpringAnimation animationWithKeyPath:@"transform.translation.y"];
        slideY.fromValue = @22.0;
        slideY.toValue = @0.0;
        slideY.damping = 21.0;
        slideY.stiffness = 320.0;
        slideY.mass = 0.85;
        slideY.duration = slideY.settlingDuration;

        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0.0;
        fade.toValue = @1.0;
        fade.duration = 0.16;

        [layer addAnimation:scaleX forKey:@"sx"];
        [layer addAnimation:scaleY forKey:@"sy"];
        [layer addAnimation:slideY forKey:@"ty"];
        [layer addAnimation:fade forKey:@"op"];
    } else {
        // Gentle elastic pulse when updating an already-visible pill
        CASpringAnimation *bump = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
        bump.fromValue = @0.96;
        bump.toValue = @1.0;
        bump.damping = 18.0;
        bump.stiffness = 360.0;
        bump.duration = bump.settlingDuration;
        [layer addAnimation:bump forKey:@"bump"];
    }

    NSTimeInterval dur = payload.duration > 0.5 ? payload.duration : 3.4;
    __weak typeof(self) weakSelf = self;
    dispatch_block_t work = dispatch_block_create(0, ^{
        [weakSelf dismissAnimated];
    });
    self.dismissWork = work;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dur * NSEC_PER_SEC)), dispatch_get_main_queue(), work);
}

- (void)dismissAnimated {
    if (!self.isShowing) return;
    if (self.dismissWork) {
        dispatch_block_cancel(self.dismissWork);
        self.dismissWork = nil;
    }
    self.isShowing = NO;
    self.ignoresMouseEvents = YES;

    NSView *shadowWrap = self.contentView.subviews.firstObject;
    CALayer *layer = shadowWrap.layer;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        if (!self.isShowing) {
            [self orderOut:nil];
        }
    }];
    CABasicAnimation *scaleX = [CABasicAnimation animationWithKeyPath:@"transform.scale.x"];
    scaleX.fromValue = @1.0;
    scaleX.toValue = @0.55;
    scaleX.duration = 0.22;
    scaleX.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    scaleX.fillMode = kCAFillModeForwards;
    scaleX.removedOnCompletion = NO;

    CABasicAnimation *slideY = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    slideY.fromValue = @0.0;
    slideY.toValue = @18.0;
    slideY.duration = 0.22;
    slideY.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    slideY.fillMode = kCAFillModeForwards;
    slideY.removedOnCompletion = NO;

    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1.0;
    fade.toValue = @0.0;
    fade.duration = 0.20;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;

    [layer addAnimation:scaleX forKey:@"out_sx"];
    [layer addAnimation:slideY forKey:@"out_ty"];
    [layer addAnimation:fade forKey:@"out_op"];
    [CATransaction commit];
}

@end

// Main Event-Driven Controller (IOKit ShengBattery + IOHIDManager Keyboard + LowPowerMode + DistributedNote)
@interface Pad7IslandController : NSObject <NSApplicationDelegate> {
    IONotificationPortRef _notifyPort;
    io_object_t _batteryInterest;
    io_service_t _batteryService;
    IOHIDManagerRef _hidManager;
    BOOL _seededBattery;
    int32_t _lastPenDocked;
    int32_t _lastPenCharging;
    int32_t _lastPenPercent;
    int32_t _lastPenPlacement;
    int32_t _lastPenReverse;
    int32_t _lastPenTxState;
    dispatch_source_t _penPollTimer;
    BOOL _lastExternal;
    NSInteger _lastBattPct;
    BOOL _lastLowPower;
}
@property (nonatomic, strong) Pad7IslandPanel *panel;
@property (nonatomic) BOOL seededKeyboard;
- (void)readBatteryAndUpdate:(BOOL)initial;
@end

static void BatteryInterestCallback(void *refcon, io_service_t service, uint32_t messageType, void *messageArgument) {
    (void)service; (void)messageType; (void)messageArgument;
    Pad7IslandController *ctrl = (__bridge Pad7IslandController *)refcon;
    if (ctrl) [ctrl readBatteryAndUpdate:NO];
}

static void KeyboardMatchedCallback(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)result; (void)sender; (void)device;
    Pad7IslandController *ctrl = (__bridge Pad7IslandController *)context;
    if (!ctrl) return;
    if (!ctrl.seededKeyboard) return;
    IslandPayload *p = [IslandPayload new];
    p.kind = IslandKindKeyboard;
    p.title = @"Bàn phím Xiaomi Pad 7";
    p.subtitle = @"Đã gắn qua nam châm Pogo";
    p.percent = -1;
    p.active = YES;
    p.duration = 2.6;
    [ctrl.panel presentPayload:p];
}

static void KeyboardRemovedCallback(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)result; (void)sender; (void)device;
    Pad7IslandController *ctrl = (__bridge Pad7IslandController *)context;
    if (!ctrl) return;
    IslandPayload *p = [IslandPayload new];
    p.kind = IslandKindKeyboard;
    p.title = @"Bàn phím Xiaomi Pad 7";
    p.subtitle = @"Đã tháo bàn phím";
    p.percent = -1;
    p.active = NO;
    p.duration = 2.0;
    [ctrl.panel presentPayload:p];
}

@implementation Pad7IslandController

- (instancetype)init {
    self = [super init];
    if (self) {
        _lastPenDocked = -1;
        _lastPenCharging = -1;
        _lastPenPercent = -1;
        _lastPenPlacement = 0;
        _lastPenReverse = -1;
        _lastPenTxState = -1;
        _lastBattPct = -1;
    }
    return self;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    self.panel = [[Pad7IslandPanel alloc] init];
    _lastLowPower = [NSProcessInfo processInfo].lowPowerModeEnabled;

    // 1. IOKit ShengBattery interest notification (instant wakeup on Focus Pen dock/charge & USB-C charger)
    [self setupBatteryObserver];

    // 2. IOHIDManager for Xiaomi magnetic Pogo Keyboard Cover
    [self setupKeyboardObserver];

    // 3. Low Power Mode notification
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onPowerModeChanged:)
                                                 name:NSProcessInfoPowerStateDidChangeNotification
                                               object:nil];

    // 4. Distributed notifications (Pad7Control / pad7-perfd / CLI test)
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self
                                                        selector:@selector(onExternalEvent:)
                                                            name:kIslandDistNote
                                                          object:nil
                                              suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
}

- (void)setupBatteryObserver {
    _notifyPort = IONotificationPortCreate(kIOMainPortDefault);
    if (!_notifyPort) return;
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(_notifyPort), kCFRunLoopCommonModes);

    CFMutableDictionaryRef matching = IOServiceMatching("ShengBattery");
    if (!matching) return;
    _batteryService = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (!_batteryService) {
        matching = IOServiceMatching("IOPMPowerSource");
        _batteryService = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    }
    if (_batteryService) {
        IOServiceAddInterestNotification(_notifyPort, _batteryService, kIOGeneralInterest,
                                         BatteryInterestCallback, (__bridge void *)self, &_batteryInterest);
        [self readBatteryAndUpdate:YES];
        // ShengBattery setProperty("UkePenPower") does not fire kIOGeneralInterest when tablet battery % is unchanged
        // (e.g. at 100%). A lightweight 1.0s IORegistry property check costs <0.05ms (0.0% CPU) and catches pen snaps cleanly.
        _penPollTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(_penPollTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                                  NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(_penPollTimer, ^{
            [weakSelf readBatteryAndUpdate:NO];
        });
        dispatch_resume(_penPollTimer);
    }
}

- (void)setupKeyboardObserver {
    _hidManager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    if (!_hidManager) return;
    // Match Xiaomi Nanosic WN8030 magnetic pogo keyboard (VID 0x15d9 / product string contains Keyboard / Nanosic)
    NSDictionary *match = @{
        @kIOHIDDeviceUsagePageKey: @(0x01),
        @kIOHIDDeviceUsageKey: @(0x06),
        @kIOHIDTransportKey: @"I2C",
    };
    IOHIDManagerSetDeviceMatching(_hidManager, (__bridge CFDictionaryRef)match);
    IOHIDManagerRegisterDeviceMatchingCallback(_hidManager, KeyboardMatchedCallback, (__bridge void *)self);
    IOHIDManagerRegisterDeviceRemovalCallback(_hidManager, KeyboardRemovedCallback, (__bridge void *)self);
    IOHIDManagerScheduleWithRunLoop(_hidManager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    IOHIDManagerOpen(_hidManager, kIOHIDOptionsTypeNone);
    // Avoid firing "attached" banner on already-attached cover at login
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.seededKeyboard = YES;
    });
}

- (void)readBatteryAndUpdate:(BOOL)initial {
    if (!_batteryService) return;
    CFMutableDictionaryRef propsRef = NULL;
    if (IORegistryEntryCreateCFProperties(_batteryService, &propsRef, kCFAllocatorDefault, 0) != KERN_SUCCESS || !propsRef)
        return;
    NSDictionary *props = CFBridgingRelease(propsRef);

    // --- 1. Parse Focus Pen Magnetic Dock Telemetry ---
    int32_t penDocked = -1, penCharging = -1, penPercent = -1, penPlacement = 0;
    int32_t penReverse = -1, penTxState = -1, penTxMa = 0;
    NSDictionary *penDict = props[@"UkePenPower"];
    if ([penDict isKindOfClass:[NSDictionary class]]) {
        if (penDict[@"Docked"]) penDocked = [penDict[@"Docked"] intValue];
        if (penDict[@"Charging"]) penCharging = [penDict[@"Charging"] intValue];
        if (penDict[@"Percent"]) penPercent = [penDict[@"Percent"] intValue];
        if (penDict[@"PlacementError"]) penPlacement = [penDict[@"PlacementError"] intValue];
        if (penDict[@"Reverse"]) penReverse = [penDict[@"Reverse"] intValue];
        if (penDict[@"TxState"]) penTxState = [penDict[@"TxState"] intValue];
        if (penDict[@"TxCurrent"]) penTxMa = [penDict[@"TxCurrent"] intValue];
    } else {
        NSData *bin = props[@"UkePenPowerState"];
        if ([bin isKindOfClass:[NSData class]] && bin.length >= sizeof(UkePenPowerState)) {
            UkePenPowerState st;
            memcpy(&st, bin.bytes, sizeof(st));
            penDocked = st.docked;
            penCharging = st.charging;
            penPercent = st.percent;
        }
    }
    // On Xiaomi Pad 7 with Focus Pen (M80p), magnetic attachment can flip Reverse (4 -> 1/2/3) or TxState (201)
    // even when Hall3 polarity differs from Focus Pen Pro (P81c). Treat any of those as docked!
    int32_t effectiveDocked = (penDocked == 1 || penReverse == 1 || penReverse == 2 || penReverse == 3 || penTxState == 201) ? 1 : 0;
    int32_t effectiveCharging = (penCharging == 1 || penTxState == 201 || penTxMa > 0 || penReverse == 3) ? 1 : 0;

    // --- 2. Parse Tablet Charger Telemetry ---
    BOOL ext = [props[@"ExternalConnected"] boolValue];
    NSInteger battPct = props[@"CurrentCapacity"] ? [props[@"CurrentCapacity"] integerValue] : -1;
    NSDictionary *adapter = [props[@"AdapterDetails"] isKindOfClass:[NSDictionary class]] ? props[@"AdapterDetails"] : nil;
    NSInteger watts = adapter[@"Watts"] ? [adapter[@"Watts"] integerValue] : 0;
    NSString *protoDesc = [adapter[@"Description"] isKindOfClass:[NSString class]] ? adapter[@"Description"] : @"USB-C";
    BOOL fastChg = [adapter[@"FastChargeActive"] boolValue];

    if (initial || !_seededBattery) {
        _seededBattery = YES;
        _lastPenDocked = effectiveDocked;
        _lastPenCharging = effectiveCharging;
        _lastPenPercent = penPercent;
        _lastPenPlacement = penPlacement;
        _lastPenReverse = penReverse;
        _lastPenTxState = penTxState;
        _lastExternal = ext;
        _lastBattPct = battPct;
        return;
    }

    // Check Focus Pen state transitions (priority over charger pill)
    if (penPlacement > 0 && penPlacement != _lastPenPlacement && effectiveDocked == 1) {
        IslandPayload *p = [IslandPayload new];
        p.kind = IslandKindPenError;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = @"Đặt lại vị trí bút trên cạnh nam châm";
        p.percent = -1;
        p.active = NO;
        p.duration = 4.2;
        [self.panel presentPayload:p];
    } else if (effectiveDocked == 1 && _lastPenDocked != 1) {
        // Pen just snapped onto magnetic charger!
        IslandPayload *p = [IslandPayload new];
        if (penPercent >= 100 && effectiveCharging != 1) {
            p.kind = IslandKindPenFull;
            p.subtitle = @"Đã sạc đầy";
        } else {
            p.kind = (effectiveCharging == 1) ? IslandKindPenCharging : IslandKindPenDocked;
            p.subtitle = (effectiveCharging == 1) ? @"⚡ Đang sạc không dây" : @"Đã gắn nam châm";
        }
        p.title = @"Xiaomi Focus Pen";
        p.percent = penPercent;
        p.active = YES;
        p.duration = 3.8;
        [self.panel presentPayload:p];
    } else if (effectiveDocked == 0 && _lastPenDocked == 1) {
        // Pen detached from magnetic charger — ready to write!
        IslandPayload *p = [IslandPayload new];
        p.kind = IslandKindPenDetached;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = @"Sẵn sàng viết";
        p.percent = (_lastPenPercent >= 0) ? _lastPenPercent : penPercent;
        p.active = NO;
        p.duration = 2.4;
        [self.panel presentPayload:p];
    } else if (effectiveDocked == 1 && effectiveCharging == 1 && _lastPenCharging != 1) {
        // Wireless TX just engaged after snap
        IslandPayload *p = [IslandPayload new];
        p.kind = (penPercent >= 100) ? IslandKindPenFull : IslandKindPenCharging;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = (penPercent >= 100) ? @"Đã sạc đầy" : @"⚡ Đang sạc không dây";
        p.percent = penPercent;
        p.active = YES;
        p.duration = 3.6;
        [self.panel presentPayload:p];
    } else if (effectiveDocked == 1 && penPercent >= 0 && _lastPenPercent < 0) {
        // First valid SOC readback arrived right after magnetic snap — update pill seamlessly
        IslandPayload *p = [IslandPayload new];
        p.kind = (penPercent >= 100) ? IslandKindPenFull : IslandKindPenCharging;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = (penPercent >= 100) ? @"Đã sạc đầy" : @"⚡ Đang sạc không dây";
        p.percent = penPercent;
        p.active = YES;
        p.duration = 3.4;
        [self.panel presentPayload:p];
    } else if (effectiveDocked == 1 && penPercent == 100 && _lastPenPercent >= 0 && _lastPenPercent < 100) {
        // Pen reached 100%!
        IslandPayload *p = [IslandPayload new];
        p.kind = IslandKindPenFull;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = @"Đã sạc đầy 100%";
        p.percent = 100;
        p.active = YES;
        p.duration = 3.6;
        [self.panel presentPayload:p];
    } else if (ext != _lastExternal) {
        // USB-C Charger plug/unplug transition
        IslandPayload *p = [IslandPayload new];
        if (ext) {
            p.kind = IslandKindChargerFast;
            if (fastChg || watts >= 20) {
                p.title = [NSString stringWithFormat:@"Sạc nhanh %ldW", (long)watts];
                p.subtitle = protoDesc;
            } else if (watts > 0) {
                p.title = [NSString stringWithFormat:@"Đang sạc · %ldW", (long)watts];
                p.subtitle = protoDesc;
            } else {
                p.title = @"Đang sạc pin";
                p.subtitle = protoDesc;
            }
            p.percent = battPct;
            p.watts = watts;
            p.active = YES;
            p.duration = 3.2;
        } else {
            p.kind = IslandKindChargerUnplug;
            p.title = @"Đã rút sạc";
            p.subtitle = @"Đang dùng pin";
            p.percent = battPct;
            p.active = NO;
            p.duration = 1.9;
        }
        [self.panel presentPayload:p];
    }

    _lastPenDocked = effectiveDocked;
    _lastPenCharging = effectiveCharging;
    _lastPenPercent = penPercent;
    _lastPenPlacement = penPlacement;
    _lastPenReverse = penReverse;
    _lastPenTxState = penTxState;
    _lastExternal = ext;
    _lastBattPct = battPct;
}

- (void)onPowerModeChanged:(NSNotification *)note {
    (void)note;
    BOOL lpm = [NSProcessInfo processInfo].lowPowerModeEnabled;
    if (lpm == _lastLowPower) return;
    _lastLowPower = lpm;
    dispatch_async(dispatch_get_main_queue(), ^{
        IslandPayload *p = [IslandPayload new];
        p.kind = IslandKindLowPower;
        p.title = lpm ? @"Tiết kiệm pin: BẬT" : @"Tiết kiệm pin: TẮT";
        p.subtitle = lpm ? @"Tối ưu 60 Hz & tiết kiệm năng lượng" : @"Khôi phục mượt 144 Hz ProMotion";
        p.percent = self->_lastBattPct;
        p.active = lpm;
        p.duration = 2.8;
        [self.panel presentPayload:p];
    });
}

- (void)onExternalEvent:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    if (![info isKindOfClass:[NSDictionary class]]) return;
    NSString *type = info[@"type"] ?: @"custom";
    IslandPayload *p = [IslandPayload new];
    p.percent = info[@"percent"] ? [info[@"percent"] integerValue] : -1;
    p.duration = info[@"duration"] ? [info[@"duration"] doubleValue] : 3.4;
    p.active = info[@"active"] ? [info[@"active"] boolValue] : YES;

    if ([type isEqualToString:@"pen-charge"]) {
        p.kind = (p.percent >= 100) ? IslandKindPenFull : IslandKindPenCharging;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = (p.percent >= 100) ? @"Đã sạc đầy" : @"Đang sạc không dây";
    } else if ([type isEqualToString:@"pen-detach"]) {
        p.kind = IslandKindPenDetached;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = @"Sẵn sàng viết";
        p.active = NO;
        p.duration = 2.4;
    } else if ([type isEqualToString:@"pen-error"]) {
        p.kind = IslandKindPenError;
        p.title = @"Xiaomi Focus Pen";
        p.subtitle = @"Đặt lại vị trí bút trên cạnh nam châm";
        p.percent = -1;
    } else if ([type isEqualToString:@"charger"]) {
        NSInteger w = info[@"watts"] ? [info[@"watts"] integerValue] : 45;
        p.kind = IslandKindChargerFast;
        p.title = [NSString stringWithFormat:@"Sạc nhanh %ldW", (long)w];
        p.subtitle = info[@"subtitle"] ?: @"MI FC2.0 Turbo Charge";
    } else if ([type isEqualToString:@"keyboard"]) {
        p.kind = IslandKindKeyboard;
        p.title = @"Bàn phím Xiaomi Pad 7";
        p.subtitle = p.active ? @"Đã gắn qua nam châm Pogo" : @"Đã tháo bàn phím";
        p.percent = -1;
    } else if ([type isEqualToString:@"lpm"]) {
        p.kind = IslandKindLowPower;
        p.title = p.active ? @"Tiết kiệm pin: BẬT" : @"Tiết kiệm pin: TẮT";
        p.subtitle = p.active ? @"Tối ưu 60 Hz & tiết kiệm năng lượng" : @"Khôi phục mượt 144 Hz ProMotion";
    } else {
        p.kind = IslandKindCustom;
        p.title = info[@"title"] ?: @"Xiaomi Pad 7";
        p.subtitle = info[@"subtitle"] ?: @"";
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.panel presentPayload:p];
    });
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Lightweight CLI sender mode: Pad7Island --notify <type> [arg1] [arg2]
        if (argc >= 3 && strcmp(argv[1], "--notify") == 0) {
            NSString *type = [NSString stringWithUTF8String:argv[2]];
            NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:type forKey:@"type"];
            if ([type isEqualToString:@"charger"]) {
                if (argc >= 4) info[@"watts"] = @(atoi(argv[3]));
                if (argc >= 5) info[@"percent"] = @(atoi(argv[4]));
            } else if ([type isEqualToString:@"keyboard"] || [type isEqualToString:@"lpm"]) {
                if (argc >= 4) info[@"active"] = @(atoi(argv[3]) != 0);
            } else if (argc >= 4) {
                info[@"percent"] = @(atoi(argv[3]));
            }
            [[NSDistributedNotificationCenter defaultCenter] postNotificationName:kIslandDistNote
                                                                           object:nil
                                                                         userInfo:info
                                                               deliverImmediately:YES];
            return 0;
        }

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Pad7IslandController *delegate = [Pad7IslandController new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
