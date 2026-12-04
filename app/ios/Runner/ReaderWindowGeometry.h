#import <UIKit/UIKit.h>

// Compile the same Runner with older SDKs, which give the app a compatibility window.
static inline NSDictionary<NSString *, id> *JFZWindowGeometry(UIView *view) {
#if __has_include(<UIKit/UIViewReservedRegion.h>)
  if (@available(iOS 27.1, *)) {
    UIVerticalBarEdge edge = view.traitCollection.verticalBarEdge;
    BOOL rtl = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSString *side = @"";
    if (edge == UIVerticalBarEdgeLeading) side = rtl ? @"right" : @"left";
    if (edge == UIVerticalBarEdgeTrailing) side = rtl ? @"left" : @"right";
    NSMutableArray *regions = [NSMutableArray array];
    for (UIViewReservedRegionKind *kind in @[UIViewReservedRegionKind.occlusionRegionKind,
                                            UIViewReservedRegionKind.divisionRegionKind]) {
      for (UIViewReservedRegion *region in [view reservedRegionsOfKind:kind]) {
        CGRect frame = CGRectIntersection(view.bounds, region.frame);
        if (CGRectIsEmpty(frame)) continue;
        [regions addObject:@[@([kind isEqual:UIViewReservedRegionKind.divisionRegionKind]),
                             @(CGRectGetMinX(frame)), @(CGRectGetMinY(frame)),
                             @(CGRectGetMaxX(frame)), @(CGRectGetMaxY(frame))]];
      }
    }
    BOOL hasFold = [view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind
                                      options:UIViewReservedRegionQueryOptionsIncludeInactive].count > 0;
    return @{@"edge": side, @"hasFold": @(hasFold), @"width": @(view.bounds.size.width),
             @"height": @(view.bounds.size.height), @"regions": regions};
  }
#endif
  return @{};
}
