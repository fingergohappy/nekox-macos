#import <AppKit/AppKit.h>
#import <objc/runtime.h>

/// Tests open real windows. Nobody who works on this Mac meanwhile shall see them or click on them.
@implementation NSWindow (NekoxTests)

+ (void)load {
    for (NSString *name in @[ @"orderFront:", @"makeKeyAndOrderFront:", @"orderFrontRegardless", @"orderWindow:relativeTo:" ]) {
        SEL original = NSSelectorFromString(name);
        SEL hidden = NSSelectorFromString([@"nekoxTests_" stringByAppendingString:name]);
        method_exchangeImplementations(class_getInstanceMethod(self, original), class_getInstanceMethod(self, hidden));
    }
}

- (void)nekoxTests_hide {
    self.alphaValue = 0;
    self.ignoresMouseEvents = YES;
}

- (void)nekoxTests_orderFront:(id)sender {
    [self nekoxTests_hide];
    [self nekoxTests_orderFront:sender];
}

- (void)nekoxTests_makeKeyAndOrderFront:(id)sender {
    [self nekoxTests_hide];
    [self nekoxTests_makeKeyAndOrderFront:sender];
}

- (void)nekoxTests_orderFrontRegardless {
    [self nekoxTests_hide];
    [self nekoxTests_orderFrontRegardless];
}

- (void)nekoxTests_orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)other {
    if (place != NSWindowOut) [self nekoxTests_hide];
    [self nekoxTests_orderWindow:place relativeTo:other];
}

@end
