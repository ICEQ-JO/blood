// Native UIKit chrome helpers for pkg/ui/ios: passthrough overlay view,
// sRGB color conversion, Liquid Glass / blur effect reconciliation, strict
// ui.Menu v1 wire decoding and anchor layer, sheet detent configuration, and
// UIAlertController construction.
#pragma once

#import <UIKit/UIKit.h>
#import "BloodSeamFrame.h"

NS_ASSUME_NONNULL_BEGIN

/// UIView subclass that passes touches through when no subview claims them.
@interface BloodPassthroughView : UIView
@end

/// Converts a non-premultiplied 8-bit sRGB color into a UIColor.
UIColor *BloodColorFromRgba8(BloodIosRgba8 color);

/// Applies UIGlassEffect (iOS 26+ SDK and runtime, when Reduce Transparency is
/// off) or a blur/opaque fallback. Never sets `alpha < 1.0` or `layer.mask` on
/// `view`.
void BloodApplyGlassEffect(UIVisualEffectView *view,
                           uint8_t style,
                           uint8_t appearance,
                           BOOL hasTint,
                           BloodIosRgba8 tint,
                           float cornerRadius,
                           BOOL capsule,
                           BOOL interactive);

/// Strictly decodes a `ui.Menu` v1 binary wire buffer (pkg/ui/menu.blood) into
/// a `UIMenu`, matching `ui.decode_menu` validation. Returns nil on empty,
/// oversized, truncated, unsupported-version, invalid-flag/tag/key-chord,
/// zero/duplicate item id, invalid UTF-8, hidden/control label scalar,
/// over-deep, or unbalanced-submenu input.
UIMenu * _Nullable BloodDecodeMenuWire(NSData * _Nullable wire,
                                       NSString * _Nullable title,
                                       void (^ _Nullable onPick)(uint32_t itemId));

/// Reconciles native glass slots (and grouped UIGlassContainerEffect wrappers
/// on iOS 26+).
@interface BloodGlassLayer : UIView
/// Stage-space rects for visible slots carrying BLOOD_IOS_GLASS_FLAG_BLOCKS_SCROLL,
/// intersected with `clipRect` when `hasClip` is YES.
@property(nonatomic, copy, readonly) NSArray<NSValue *> *blockingRects;
@property(nonatomic, readonly) NSUInteger slotCount;

- (void)applySlots:(NSArray<BloodGlassSlot *> *)slots;
- (void)refreshForEnvironmentChange;
@end

/// Reconciles PRIMARY_TAP transparent UIButtons and indexes CONTEXT_LONG_PRESS anchors.
@interface BloodMenuLayer : BloodPassthroughView
@property(nonatomic, copy, readonly) NSArray<UIButton *> *visiblePrimaryButtons;
@property(nonatomic, readonly) NSUInteger totalAnchorCount;
@property(nonatomic, readonly) NSUInteger primaryCount;
@property(nonatomic, readonly) NSUInteger contextCount;

/// Updates primary-tap buttons and context-menu anchors. Primary-tap anchors
/// whose `menuWire` fails `BloodDecodeMenuWire` are kept hidden.
- (void)applyAnchors:(NSArray<BloodMenuAnchor *> *)anchors
       blockingRects:(NSArray<NSValue *> *)blockingRects
              onPick:(void (^ _Nullable)(uint64_t anchorId, uint32_t itemId))onPick;

- (nullable BloodMenuAnchor *)contextAnchorAtPoint:(CGPoint)point
                                     blockingRects:(NSArray<NSValue *> *)blockingRects;
@end

/// Identifier used for custom-height sheet detents.
FOUNDATION_EXPORT UISheetPresentationControllerDetentIdentifier const BloodSheetCustomDetentIdentifier;

/// Configures a UISheetPresentationController from a decoded BloodSheetSpec.
/// `BLOOD_IOS_SHEET_FLAG_GLASS_BACKGROUND` is applied by the hosting sheet
/// view controller rather than the presentation controller.
void BloodConfigureSheetPresentation(UISheetPresentationController *sheet,
                                     BloodSheetSpec *spec,
                                     BOOL updateSelectedDetent);

/// Builds a UIAlertController (UIAlertControllerStyleAlert) from a decoded
/// BloodAlertSlot. `onResult` receives `slot.alertId` and `UI_ALERT_CONFIRM`
/// or `UI_ALERT_CANCEL` from `ui_host_abi.h`.
UIAlertController *BloodBuildAlertController(BloodAlertSlot *slot,
                                             void (^ _Nullable onResult)(int32_t alertId, int32_t result));

NS_ASSUME_NONNULL_END
