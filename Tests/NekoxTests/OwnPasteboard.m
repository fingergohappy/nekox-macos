#import <AppKit/AppKit.h>
#import <objc/runtime.h>

/// The tests copy into a pasteboard of their own. The clipboard belongs to whoever works on this Mac meanwhile.
@implementation NSPasteboard (NekoxTests)

+ (void)load {
    method_exchangeImplementations(
        class_getClassMethod(self, @selector(generalPasteboard)), class_getClassMethod(self, @selector(nekoxTests_generalPasteboard))
    );
}

+ (NSPasteboard *)nekoxTests_generalPasteboard {
    static NSPasteboard *own;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ own = [NSPasteboard pasteboardWithUniqueName]; });
    return own;
}

@end
