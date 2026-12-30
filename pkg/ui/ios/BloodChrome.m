#import "BloodChrome.h"
#import <QuartzCore/QuartzCore.h>
#include "../ui_host_abi.h"
#include <math.h>
#include <string.h>

#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_0
#define BLOOD_IOS_HAS_GLASS_SDK 1
#else
#define BLOOD_IOS_HAS_GLASS_SDK 0
#endif

UISheetPresentationControllerDetentIdentifier const BloodSheetCustomDetentIdentifier = @"blood.sheet.custom";

#pragma mark - Passthrough & Color Helpers

@implementation BloodPassthroughView
- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;
}
@end

UIColor *BloodColorFromRgba8(BloodIosRgba8 c) {
    return [UIColor colorWithRed:(CGFloat)c.r / 255.0
                           green:(CGFloat)c.g / 255.0
                            blue:(CGFloat)c.b / 255.0
                           alpha:(CGFloat)c.a / 255.0];
}

static inline bool rgba_equal(BloodIosRgba8 a, BloodIosRgba8 b) {
    return a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a;
}

void BloodApplyGlassEffect(UIVisualEffectView *view,
                           uint8_t style,
                           uint8_t appearance,
                           BOOL hasTint,
                           BloodIosRgba8 tint,
                           float cornerRadius,
                           BOOL capsule,
                           BOOL interactive) {
    BOOL isLight = (appearance == BLOOD_IOS_GLASS_APPEARANCE_LIGHT);
    view.overrideUserInterfaceStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    BOOL reduceTransparency = UIAccessibilityIsReduceTransparencyEnabled();
    BOOL useTint = hasTint && tint.a > 0u;
    CGFloat tintAlpha = useTint ? (CGFloat)tint.a / 255.0 : 0.0;
    CGFloat radius = isfinite(cornerRadius) ? (CGFloat)fmaxf(cornerRadius, 0.0f) : 0.0;

#if BLOOD_IOS_HAS_GLASS_SDK
    if (@available(iOS 26.0, *)) {
        if (!reduceTransparency) {
            UIGlassEffectStyle gStyle = (style == BLOOD_IOS_GLASS_STYLE_CLEAR)
                ? UIGlassEffectStyleClear
                : UIGlassEffectStyleRegular;
            UIGlassEffect *glass = [UIGlassEffect effectWithStyle:gStyle];
            glass.interactive = interactive;
            glass.tintColor = useTint ? BloodColorFromRgba8(tint) : nil;
            view.backgroundColor = UIColor.clearColor;
            view.contentView.backgroundColor = UIColor.clearColor;
            view.clipsToBounds = NO;
            view.layer.cornerRadius = 0.0;
            view.effect = glass;
            if (capsule) {
                view.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
            } else {
                view.cornerConfiguration = [UICornerConfiguration configurationWithRadius:[UICornerRadius fixedRadius:radius]];
            }
            return;
        }
    }
#else
    (void)style;
    (void)interactive;
#endif

    // Fallback for Reduce Transparency, iOS < 26, or SDKs older than iOS 26.
    CGFloat effRadius = capsule ? MIN(view.bounds.size.width, view.bounds.size.height) * 0.5 : radius;
    view.layer.cornerRadius = effRadius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.clipsToBounds = YES;
    if (reduceTransparency) {
        view.effect = nil;
        if (tintAlpha > 0.5) {
            BloodIosRgba8 opaque = { tint.r, tint.g, tint.b, 255u };
            view.backgroundColor = BloodColorFromRgba8(opaque);
        } else {
            view.backgroundColor = isLight
                ? [UIColor colorWithWhite:0.93 alpha:1.0]
                : [UIColor colorWithRed:0.11 green:0.11 blue:0.13 alpha:1.0];
        }
        view.contentView.backgroundColor = (useTint && tintAlpha <= 0.5)
            ? BloodColorFromRgba8(tint)
            : UIColor.clearColor;
    } else {
        UIBlurEffectStyle bStyle = isLight
            ? UIBlurEffectStyleSystemThickMaterialLight
            : UIBlurEffectStyleSystemThickMaterialDark;
        view.effect = [UIBlurEffect effectWithStyle:bStyle];
        view.backgroundColor = UIColor.clearColor;
        view.contentView.backgroundColor = useTint ? BloodColorFromRgba8(tint) : UIColor.clearColor;
    }
}

#pragma mark - ui.Menu v1 Wire Decoder

static inline bool is_hidden_or_control(uint32_t cp) {
    // Mirrors ui.tokens.is_hidden_or_control (pkg/ui/tokens/text.blood).
    return cp <= 0x1Fu
        || cp == 0x7Fu
        || (cp >= 0x80u && cp <= 0x9Fu)
        || cp == 0x00ADu
        || cp == 0x061Cu
        || cp == 0x180Eu
        || (cp >= 0x200Bu && cp <= 0x200Fu)
        || cp == 0x2028u
        || cp == 0x2029u
        || (cp >= 0x202Au && cp <= 0x202Eu)
        || (cp >= 0x2060u && cp <= 0x2064u)
        || (cp >= 0x2066u && cp <= 0x2069u) // bidi isolate formatters
        || (cp >= 0x206Au && cp <= 0x206Fu)
        || cp == 0xFEFFu
        || (cp >= 0xFFF9u && cp <= 0xFFFBu)
        || (cp >= 0xE0000u && cp <= 0xE007Fu);
}

static inline bool is_valid_menu_key_code(uint32_t cp) {
    // KEY_TAB=9, KEY_ENTER=13, KEY_ESCAPE=27, KEY_BACKSPACE=127 (pkg/ui/tokens/keys.blood).
    if (cp == 9u || cp == 13u || cp == 27u || cp == 127u) return true;
    return cp <= 0x10FFFFu
        && !(cp >= 0xD800u && cp <= 0xDFFFu)
        && !is_hidden_or_control(cp);
}

static inline uint16_t load_u16_le(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8u));
}

static inline uint32_t load_u32_le(const uint8_t *p) {
    return (uint32_t)p[0]
         | ((uint32_t)p[1] << 8u)
         | ((uint32_t)p[2] << 16u)
         | ((uint32_t)p[3] << 24u);
}

static NSString * _Nullable decode_menu_label(const uint8_t *p, size_t len) {
    if (len == 0u) return @"";
    NSString *s = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
    if (!s) return nil;
    // Validate every Unicode scalar against ui.tokens.is_hidden_or_control.
    NSUInteger u16Len = s.length;
    for (NSUInteger i = 0; i < u16Len; i++) {
        unichar ch = [s characterAtIndex:i];
        uint32_t cp = (uint32_t)ch;
        if (ch >= 0xD800u && ch <= 0xDBFFu) {
            if (i + 1u >= u16Len) return nil;
            unichar lo = [s characterAtIndex:++i];
            if (lo < 0xDC00u || lo > 0xDFFFu) return nil;
            cp = 0x10000u + (((uint32_t)(ch - 0xD800u) << 10u) | (uint32_t)(lo - 0xDC00u));
        } else if (ch >= 0xDC00u && ch <= 0xDFFFu) {
            return nil;
        }
        if (is_hidden_or_control(cp)) return nil;
    }
    return s;
}

@interface BloodMenuBuilderFrame : NSObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic, strong) NSMutableArray<NSMutableArray<UIMenuElement *> *> *sections;
- (instancetype)initWithTitle:(NSString *)title;
- (UIMenu *)buildMenu;
@end

@implementation BloodMenuBuilderFrame
- (instancetype)initWithTitle:(NSString *)title {
    if (!(self = [super init])) return nil;
    _title = [title copy] ?: @"";
    _sections = [NSMutableArray arrayWithObject:[NSMutableArray array]];
    return self;
}

- (UIMenu *)buildMenu {
    NSMutableArray<NSArray<UIMenuElement *> *> *nonEmpty = [NSMutableArray array];
    for (NSMutableArray<UIMenuElement *> *sec in _sections) {
        if (sec.count > 0) [nonEmpty addObject:sec];
    }
    if (nonEmpty.count == 0) {
        return [UIMenu menuWithTitle:_title children:@[]];
    }
    if (nonEmpty.count == 1) {
        return [UIMenu menuWithTitle:_title children:nonEmpty[0]];
    }
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray arrayWithCapacity:nonEmpty.count];
    for (NSArray<UIMenuElement *> *sec in nonEmpty) {
        [children addObject:[UIMenu menuWithTitle:@""
                                            image:nil
                                       identifier:nil
                                          options:UIMenuOptionsDisplayInline
                                         children:sec]];
    }
    return [UIMenu menuWithTitle:_title children:children];
}
@end

static const uint8_t kMenuItemFlagsMask =
    BLOOD_IOS_MENU_ITEM_ENABLED |
    BLOOD_IOS_MENU_ITEM_CHECKED |
    BLOOD_IOS_MENU_ITEM_HAS_KEY;

UIMenu * _Nullable BloodDecodeMenuWire(NSData * _Nullable wire,
                                       NSString * _Nullable title,
                                       void (^ _Nullable onPick)(uint32_t itemId)) {
    if (!wire || wire.length == 0u || wire.length > BLOOD_IOS_MAX_MENU_WIRE_BYTES) return nil;
    const uint8_t *bytes = (const uint8_t *)wire.bytes;
    if (!bytes) return nil;
    size_t n = (size_t)wire.length;
    if (bytes[0] != BLOOD_IOS_MENU_WIRE_VERSION) return nil;

    NSString *rootTitle = title ?: @"";
    NSMutableArray<BloodMenuBuilderFrame *> *stack =
        [NSMutableArray arrayWithObject:[[BloodMenuBuilderFrame alloc] initWithTitle:rootTitle]];
    NSMutableSet<NSNumber *> *seenIds = [NSMutableSet set];
    size_t pos = 1u;
    size_t nodeCount = 0u;
    uint32_t depth = 0u;

    while (pos < n) {
        if (nodeCount >= BLOOD_IOS_MAX_MENU_NODES) return nil;
        uint8_t tag = bytes[pos++];
        if (tag == BLOOD_IOS_MENU_TAG_ITEM) {
            if (n - pos < 7u) return nil;
            uint8_t flags = bytes[pos];
            if ((flags & (uint8_t)~kMenuItemFlagsMask) != 0u) return nil;
            uint32_t itemId = load_u32_le(bytes + pos + 1u);
            if (itemId == 0u) return nil;
            NSNumber *idKey = @(itemId);
            if ([seenIds containsObject:idKey]) return nil;
            uint16_t labelLen = load_u16_le(bytes + pos + 5u);
            pos += 7u;
            if (labelLen > BLOOD_IOS_MAX_MENU_LABEL_BYTES || n - pos < labelLen) return nil;
            NSString *label = decode_menu_label(bytes + pos, labelLen);
            if (!label) return nil;
            pos += labelLen;
            if (flags & BLOOD_IOS_MENU_ITEM_HAS_KEY) {
                if (n - pos < 6u) return nil;
                uint32_t keyCode = load_u32_le(bytes + pos);
                uint16_t mods = load_u16_le(bytes + pos + 4u);
                pos += 6u;
                if (!is_valid_menu_key_code(keyCode) || (mods & (uint16_t)~BLOOD_IOS_MENU_MODS_MASK) != 0u) {
                    return nil;
                }
            }
            [seenIds addObject:idKey];
            UIAction *action = [UIAction actionWithTitle:label
                                                   image:nil
                                              identifier:nil
                                                 handler:^(__kindof UIAction * _Nonnull act) {
                (void)act;
                if (onPick) onPick(itemId);
            }];
            action.attributes = (flags & BLOOD_IOS_MENU_ITEM_ENABLED) ? 0 : UIMenuElementAttributesDisabled;
            action.state = (flags & BLOOD_IOS_MENU_ITEM_CHECKED) ? UIMenuElementStateOn : UIMenuElementStateOff;
            [stack.lastObject.sections.lastObject addObject:action];
            nodeCount += 1u;
        } else if (tag == BLOOD_IOS_MENU_TAG_LINE) {
            BloodMenuBuilderFrame *top = stack.lastObject;
            if (top.sections.lastObject.count > 0) {
                [top.sections addObject:[NSMutableArray array]];
            }
            nodeCount += 1u;
        } else if (tag == BLOOD_IOS_MENU_TAG_SUBMENU_START) {
            if (depth >= BLOOD_IOS_MAX_MENU_DEPTH) return nil;
            if (n - pos < 2u) return nil;
            uint16_t labelLen = load_u16_le(bytes + pos);
            pos += 2u;
            if (labelLen > BLOOD_IOS_MAX_MENU_LABEL_BYTES || n - pos < labelLen) return nil;
            NSString *label = decode_menu_label(bytes + pos, labelLen);
            if (!label) return nil;
            pos += labelLen;
            depth += 1u;
            [stack addObject:[[BloodMenuBuilderFrame alloc] initWithTitle:label]];
            nodeCount += 1u;
        } else if (tag == BLOOD_IOS_MENU_TAG_SUBMENU_END) {
            if (depth == 0u) return nil;
            depth -= 1u;
            BloodMenuBuilderFrame *sub = stack.lastObject;
            [stack removeLastObject];
            [stack.lastObject.sections.lastObject addObject:[sub buildMenu]];
            nodeCount += 1u;
        } else {
            return nil;
        }
    }

    if (depth != 0u) return nil;
    return [stack.firstObject buildMenu];
}

#pragma mark - BloodGlassLayer

static CGRect visible_rect_for_clip(CGRect rect, BOOL hasClip, CGRect clipRect) {
    if (rect.size.width <= 0.0 || rect.size.height <= 0.0) return CGRectNull;
    if (!hasClip) return rect;
    if (clipRect.size.width <= 0.0 || clipRect.size.height <= 0.0) return CGRectNull;
    CGRect inter = CGRectIntersection(rect, clipRect);
    if (CGRectIsNull(inter) || inter.size.width <= 0.0 || inter.size.height <= 0.0) return CGRectNull;
    return inter;
}

@implementation BloodGlassLayer {
    NSMutableDictionary<NSNumber *, UIVisualEffectView *> *_slotViews;
    NSMutableDictionary<NSNumber *, UIView *> *_clipViews;
    NSMutableDictionary<NSNumber *, BloodGlassSlot *> *_appliedSlots;
    NSMutableDictionary<NSNumber *, UIView *> *_groupViews;
    NSArray<BloodGlassSlot *> *_lastSlots;
    NSArray<NSValue *> *_blockingRects;
    BOOL _lastReduceTransparency;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _slotViews = [[NSMutableDictionary alloc] init];
    _clipViews = [[NSMutableDictionary alloc] init];
    _appliedSlots = [[NSMutableDictionary alloc] init];
    _groupViews = [[NSMutableDictionary alloc] init];
    _lastSlots = @[];
    _blockingRects = @[];
    return self;
}

- (NSArray<NSValue *> *)blockingRects {
    return _blockingRects;
}

- (NSUInteger)slotCount {
    return _slotViews.count;
}

- (UIView *)ensureGroupViewForId:(uint32_t)groupId useGlassContainer:(BOOL)useGlassContainer {
    NSNumber *key = @(groupId);
    UIView *existing = _groupViews[key];
    BOOL isEffectView = [existing isKindOfClass:UIVisualEffectView.class];
    if (existing && isEffectView == useGlassContainer) {
        return existing;
    }
    [existing removeFromSuperview];
    UIView *created = nil;
#if BLOOD_IOS_HAS_GLASS_SDK
    if (useGlassContainer) {
        if (@available(iOS 26.0, *)) {
            UIGlassContainerEffect *container = [[UIGlassContainerEffect alloc] init];
            container.spacing = 10.0;
            UIVisualEffectView *ev = [[UIVisualEffectView alloc] initWithEffect:container];
            ev.backgroundColor = UIColor.clearColor;
            ev.clipsToBounds = NO;
            ev.contentView.clipsToBounds = NO;
            ev.userInteractionEnabled = NO;
            created = ev;
        }
    }
#else
    (void)useGlassContainer;
#endif
    if (!created) {
        created = [[UIView alloc] initWithFrame:CGRectZero];
        created.backgroundColor = UIColor.clearColor;
        created.clipsToBounds = NO;
        created.userInteractionEnabled = NO;
    }
    _groupViews[key] = created;
    [self addSubview:created];
    return created;
}

- (void)applySlots:(NSArray<BloodGlassSlot *> *)slots {
    _lastSlots = [slots copy] ?: @[];
    BOOL reduceTransparency = UIAccessibilityIsReduceTransparencyEnabled();
    BOOL rtChanged = (reduceTransparency != _lastReduceTransparency);
    _lastReduceTransparency = reduceTransparency;
    BOOL useGlassContainer = NO;
#if BLOOD_IOS_HAS_GLASS_SDK
    if (@available(iOS 26.0, *)) {
        useGlassContainer = !reduceTransparency;
    }
#endif

    NSMutableDictionary<NSNumber *, NSValue *> *groupUnions = [NSMutableDictionary dictionary];
    NSMutableArray<NSValue *> *blocking = [NSMutableArray array];
    for (BloodGlassSlot *slot in _lastSlots) {
        CGRect vis = visible_rect_for_clip(slot.rect, slot.hasClip, slot.clipRect);
        if (CGRectIsNull(vis)) continue;
        if (slot.flags & BLOOD_IOS_GLASS_FLAG_BLOCKS_SCROLL) {
            [blocking addObject:[NSValue valueWithCGRect:vis]];
        }
        if (slot.hasGroup) {
            NSNumber *gKey = @(slot.groupId);
            NSValue *prev = groupUnions[gKey];
            CGRect u = prev ? CGRectUnion(prev.CGRectValue, slot.rect) : slot.rect;
            groupUnions[gKey] = [NSValue valueWithCGRect:u];
        }
    }
    _blockingRects = [blocking copy];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    NSMutableSet<NSNumber *> *liveGroups = [NSMutableSet setWithArray:groupUnions.allKeys];
    for (NSNumber *gKey in [groupUnions.allKeys copy]) {
        groupUnions[gKey] = [NSValue valueWithCGRect:CGRectInset(groupUnions[gKey].CGRectValue, -8.0, -8.0)];
    }
    for (NSNumber *gKey in groupUnions) {
        UIView *gv = [self ensureGroupViewForId:gKey.unsignedIntValue useGlassContainer:useGlassContainer];
        CGRect u = groupUnions[gKey].CGRectValue;
        if (!CGRectEqualToRect(gv.frame, u)) {
            gv.frame = u;
        }
    }

    NSMutableSet<NSNumber *> *liveSlots = [NSMutableSet setWithCapacity:_lastSlots.count];
    NSMutableSet<NSNumber *> *liveClips = [NSMutableSet set];
    for (BloodGlassSlot *slot in _lastSlots) {
        CGRect vis = visible_rect_for_clip(slot.rect, slot.hasClip, slot.clipRect);
        if (CGRectIsNull(vis)) continue;
        NSNumber *sKey = @(slot.slotId);
        [liveSlots addObject:sKey];
        UIVisualEffectView *ev = _slotViews[sKey];
        if (!ev) {
            ev = [[UIVisualEffectView alloc] initWithEffect:nil];
            ev.userInteractionEnabled = NO;
            _slotViews[sKey] = ev;
        }

        UIView *targetParent = self;
        CGRect localRect = slot.rect;
        if (slot.hasGroup) {
            // Grouped slots stay direct children of the container so UIGlassContainerEffect merges them.
            NSNumber *gKey = @(slot.groupId);
            UIView *gv = _groupViews[gKey];
            CGRect u = groupUnions[gKey].CGRectValue;
            targetParent = [gv isKindOfClass:UIVisualEffectView.class]
                ? ((UIVisualEffectView *)gv).contentView
                : gv;
            localRect = CGRectOffset(slot.rect, -u.origin.x, -u.origin.y);
        } else if (slot.hasClip && !CGRectContainsRect(slot.clipRect, slot.rect)) {
            // Clip via a wrapper view rather than layer.mask on the UIVisualEffectView.
            [liveClips addObject:sKey];
            UIView *cv = _clipViews[sKey];
            if (!cv) {
                cv = [[UIView alloc] initWithFrame:CGRectZero];
                cv.backgroundColor = UIColor.clearColor;
                cv.clipsToBounds = YES;
                cv.userInteractionEnabled = NO;
                _clipViews[sKey] = cv;
                [self addSubview:cv];
            }
            if (!CGRectEqualToRect(cv.frame, slot.clipRect)) {
                cv.frame = slot.clipRect;
            }
            targetParent = cv;
            localRect = CGRectOffset(slot.rect, -slot.clipRect.origin.x, -slot.clipRect.origin.y);
        }
        if (ev.superview != targetParent) {
            [targetParent addSubview:ev];
        }
        if (!CGRectEqualToRect(ev.frame, localRect)) {
            ev.frame = localRect;
        }

        uint8_t styleMask = BLOOD_IOS_GLASS_FLAG_CAPSULE | BLOOD_IOS_GLASS_FLAG_INTERACTIVE;
        BOOL capsule = (slot.flags & BLOOD_IOS_GLASS_FLAG_CAPSULE) != 0u;
        BOOL interactive = (slot.flags & BLOOD_IOS_GLASS_FLAG_INTERACTIVE) != 0u;
        BloodGlassSlot *prev = _appliedSlots[sKey];
        BOOL needsEffect = !prev || rtChanged ||
            prev.style != slot.style ||
            prev.appearance != slot.appearance ||
            prev.hasTint != slot.hasTint ||
            (slot.hasTint && !rgba_equal(prev.tint, slot.tint)) ||
            fabsf(prev.cornerRadius - slot.cornerRadius) > 0.0005f ||
            (prev.flags & styleMask) != (slot.flags & styleMask) ||
            (!useGlassContainer && capsule && !CGSizeEqualToSize(prev.rect.size, slot.rect.size));
        if (needsEffect) {
            BloodApplyGlassEffect(ev,
                                  slot.style,
                                  slot.appearance,
                                  slot.hasTint,
                                  slot.tint,
                                  slot.cornerRadius,
                                  capsule,
                                  interactive);
            _appliedSlots[sKey] = slot;
        }
    }

    for (NSNumber *sKey in [_slotViews.allKeys copy]) {
        if (![liveSlots containsObject:sKey]) {
            [_slotViews[sKey] removeFromSuperview];
            [_slotViews removeObjectForKey:sKey];
            [_appliedSlots removeObjectForKey:sKey];
        }
    }
    for (NSNumber *cKey in [_clipViews.allKeys copy]) {
        if (![liveClips containsObject:cKey]) {
            [_clipViews[cKey] removeFromSuperview];
            [_clipViews removeObjectForKey:cKey];
        }
    }
    for (NSNumber *gKey in [_groupViews.allKeys copy]) {
        if (![liveGroups containsObject:gKey]) {
            [_groupViews[gKey] removeFromSuperview];
            [_groupViews removeObjectForKey:gKey];
        }
    }

    [CATransaction commit];
}

- (void)refreshForEnvironmentChange {
    [_appliedSlots removeAllObjects];
    [self applySlots:_lastSlots];
}

@end

#pragma mark - BloodMenuLayer

@interface BloodMenuButtonEntry : NSObject
@property(nonatomic, strong) UIButton *button;
@property(nonatomic, copy) NSData *wire;
@property(nonatomic) BOOL valid;
@end

@implementation BloodMenuButtonEntry
@end

@implementation BloodMenuLayer {
    NSMutableDictionary<NSNumber *, BloodMenuButtonEntry *> *_primaryEntries;
    NSArray<UIButton *> *_visiblePrimaryButtons;
    NSArray<BloodMenuAnchor *> *_contextAnchors;
    void (^_onPick)(uint64_t anchorId, uint32_t itemId);
    NSUInteger _totalAnchorCount;
    NSUInteger _primaryCount;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    _primaryEntries = [[NSMutableDictionary alloc] init];
    _visiblePrimaryButtons = @[];
    _contextAnchors = @[];
    return self;
}

- (NSArray<UIButton *> *)visiblePrimaryButtons {
    return _visiblePrimaryButtons;
}

- (NSUInteger)totalAnchorCount {
    return _totalAnchorCount;
}

- (NSUInteger)primaryCount {
    return _primaryCount;
}

- (NSUInteger)contextCount {
    return _contextAnchors.count;
}

- (void)dispatchPickForAnchor:(uint64_t)anchorId itemId:(uint32_t)itemId {
    void (^cb)(uint64_t, uint32_t) = _onPick;
    if (cb) cb(anchorId, itemId);
}

- (void)applyAnchors:(NSArray<BloodMenuAnchor *> *)anchors
       blockingRects:(NSArray<NSValue *> *)blockingRects
              onPick:(void (^ _Nullable)(uint64_t anchorId, uint32_t itemId))onPick {
    _onPick = [onPick copy];
    _totalAnchorCount = anchors.count;
    NSMutableSet<NSNumber *> *livePrimary = [NSMutableSet set];
    NSMutableArray<UIButton *> *visible = [NSMutableArray array];
    NSMutableArray<BloodMenuAnchor *> *context = [NSMutableArray array];
    NSUInteger primaryTotal = 0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    __weak typeof(self) weakSelf = self;
    for (BloodMenuAnchor *anchor in anchors) {
        if (anchor.flags & BLOOD_IOS_MENU_FLAG_CONTEXT_LONG_PRESS) {
            [context addObject:anchor];
        }
        if (!(anchor.flags & BLOOD_IOS_MENU_FLAG_PRIMARY_TAP)) continue;
        primaryTotal += 1;

        NSNumber *key = @(anchor.anchorId);
        [livePrimary addObject:key];
        BloodMenuButtonEntry *entry = _primaryEntries[key];
        if (!entry) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.backgroundColor = UIColor.clearColor;
            btn.showsMenuAsPrimaryAction = YES;
            btn.accessibilityLabel = @"Menu";
            entry = [[BloodMenuButtonEntry alloc] init];
            entry.button = btn;
            _primaryEntries[key] = entry;
            [self addSubview:btn];
        }

        if (!entry.wire || ![entry.wire isEqualToData:anchor.menuWire]) {
            uint64_t aid = anchor.anchorId;
            entry.wire = anchor.menuWire;
            UIMenu *decoded = BloodDecodeMenuWire(anchor.menuWire, @"", ^(uint32_t itemId) {
                [weakSelf dispatchPickForAnchor:aid itemId:itemId];
            });
            entry.valid = (decoded != nil);
            entry.button.menu = decoded;
        }

        CGRect vis = visible_rect_for_clip(anchor.rect, anchor.hasClip, anchor.clipRect);
        BOOL hidden = !entry.valid || CGRectIsNull(vis) || vis.size.width < 1.0 || vis.size.height < 1.0;
        if (!hidden && !(anchor.flags & BLOOD_IOS_MENU_FLAG_OVERLAY)) {
            CGPoint mid = CGPointMake(CGRectGetMidX(vis), CGRectGetMidY(vis));
            for (NSValue *bv in blockingRects) {
                if (CGRectContainsPoint(bv.CGRectValue, mid)) {
                    hidden = YES;
                    break;
                }
            }
        }
        entry.button.hidden = hidden;
        if (!hidden) {
            if (!CGRectEqualToRect(entry.button.frame, vis)) {
                entry.button.frame = vis;
            }
            [visible addObject:entry.button];
        }
    }

    for (NSNumber *key in [_primaryEntries.allKeys copy]) {
        if (![livePrimary containsObject:key]) {
            [_primaryEntries[key].button removeFromSuperview];
            [_primaryEntries removeObjectForKey:key];
        }
    }

    [CATransaction commit];

    _primaryCount = primaryTotal;
    _visiblePrimaryButtons = [visible copy];
    _contextAnchors = [context copy];
}

- (nullable BloodMenuAnchor *)contextAnchorAtPoint:(CGPoint)point
                                     blockingRects:(NSArray<NSValue *> *)blockingRects {
    for (BloodMenuAnchor *anchor in [_contextAnchors reverseObjectEnumerator]) {
        if (!(anchor.flags & BLOOD_IOS_MENU_FLAG_OVERLAY)) {
            BOOL blocked = NO;
            for (NSValue *bv in blockingRects) {
                if (CGRectContainsPoint(bv.CGRectValue, point)) {
                    blocked = YES;
                    break;
                }
            }
            if (blocked) continue;
        }
        if (anchor.hasClip && (anchor.clipRect.size.width <= 0.0 || anchor.clipRect.size.height <= 0.0 ||
                               !CGRectContainsPoint(anchor.clipRect, point))) {
            continue;
        }
        if (CGRectContainsPoint(anchor.rect, point)) return anchor;
    }
    return nil;
}

@end

#pragma mark - Sheet & Alert Helpers

void BloodConfigureSheetPresentation(UISheetPresentationController *sheet,
                                     BloodSheetSpec *spec,
                                     BOOL updateSelectedDetent) {
    NSMutableArray<UISheetPresentationControllerDetent *> *detents = [NSMutableArray array];
    BOOL hasValidCustom = (spec.detents & BLOOD_IOS_DETENT_FLAG_CUSTOM) != 0u &&
                          spec.hasCustomHeight && isfinite(spec.customHeight) && spec.customHeight > 0.0f;
    if (hasValidCustom) {
        CGFloat target = (CGFloat)spec.customHeight;
        UISheetPresentationControllerDetent *custom =
            [UISheetPresentationControllerDetent
                customDetentWithIdentifier:BloodSheetCustomDetentIdentifier
                                  resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            return MIN(target, context.maximumDetentValue);
        }];
        [detents addObject:custom];
    }
    if (spec.detents & BLOOD_IOS_DETENT_FLAG_MEDIUM) {
        [detents addObject:UISheetPresentationControllerDetent.mediumDetent];
    }
    if (spec.detents & BLOOD_IOS_DETENT_FLAG_LARGE) {
        [detents addObject:UISheetPresentationControllerDetent.largeDetent];
    }
    if (detents.count == 0) {
        [detents addObject:UISheetPresentationControllerDetent.mediumDetent];
        [detents addObject:UISheetPresentationControllerDetent.largeDetent];
    }
    sheet.detents = detents;
    sheet.prefersGrabberVisible = (spec.flags & BLOOD_IOS_SHEET_FLAG_GRABBER) != 0u;
    sheet.prefersScrollingExpandsWhenScrolledToEdge = (spec.flags & BLOOD_IOS_SHEET_FLAG_SCROLL_EXPANDS) != 0u;
    sheet.largestUndimmedDetentIdentifier = (spec.flags & BLOOD_IOS_SHEET_FLAG_UNDIMMED_MEDIUM)
        ? UISheetPresentationControllerDetentIdentifierMedium
        : nil;

    if (updateSelectedDetent) {
        if (spec.selectedDetent == BLOOD_IOS_DETENT_MEDIUM && (spec.detents & BLOOD_IOS_DETENT_FLAG_MEDIUM)) {
            sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
        } else if (spec.selectedDetent == BLOOD_IOS_DETENT_LARGE && (spec.detents & BLOOD_IOS_DETENT_FLAG_LARGE)) {
            sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
        } else if (spec.selectedDetent == BLOOD_IOS_DETENT_CUSTOM && hasValidCustom) {
            sheet.selectedDetentIdentifier = BloodSheetCustomDetentIdentifier;
        }
    }
}

UIAlertController *BloodBuildAlertController(BloodAlertSlot *slot,
                                             void (^ _Nullable onResult)(int32_t alertId, int32_t result)) {
    NSString *title = slot.title.length > 0 ? slot.title : nil;
    NSString *message = slot.message.length > 0 ? slot.message : nil;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    int32_t alertId = slot.alertId;
    if (slot.cancel && slot.cancel.length > 0) {
        [ac addAction:[UIAlertAction actionWithTitle:slot.cancel
                                               style:UIAlertActionStyleCancel
                                             handler:^(UIAlertAction * _Nonnull a) {
            (void)a;
            if (onResult) onResult(alertId, UI_ALERT_CANCEL);
        }]];
    }
    UIAlertActionStyle confirmStyle = ((uint64_t)slot.flags & UI_ALERT_DESTRUCTIVE)
        ? UIAlertActionStyleDestructive
        : UIAlertActionStyleDefault;
    [ac addAction:[UIAlertAction actionWithTitle:slot.confirm
                                           style:confirmStyle
                                         handler:^(UIAlertAction * _Nonnull a) {
        (void)a;
        if (onResult) onResult(alertId, UI_ALERT_CONFIRM);
    }]];
    return ac;
}
