// Turns the app it is loaded into to a floating notes window: always on top,
// on every Space, over full screen apps, with no Dock icon or cmd-tab entry.
// Dragging the top strip, or anywhere with cmd held, moves the window.
// It is loaded with DYLD_INSERT_LIBRARIES from the app's Info.plist.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

static const NSWindowCollectionBehavior kBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                                    NSWindowCollectionBehaviorFullScreenAuxiliary;

static const CGFloat kDragStripHeight = 22;
static const CGFloat kResizeEdge = 4;

static void swizzle(Class cls, SEL original, SEL replacement) {
  Method from = class_getInstanceMethod(cls, original);
  Method to = class_getInstanceMethod(cls, replacement);
  method_exchangeImplementations(from, to);
}

@implementation NSApplication (FloatingNotes)
- (BOOL)fn_setActivationPolicy:(NSApplicationActivationPolicy)policy {
  return [self fn_setActivationPolicy:NSApplicationActivationPolicyAccessory];
}
@end

@implementation NSWindow (FloatingNotes)
- (void)fn_float {
  if (!self.canBecomeMainWindow) {
    return;
  }
  self.level = NSFloatingWindowLevel;
  self.collectionBehavior = kBehavior;
  for (NSWindowButton button = NSWindowCloseButton; button <= NSWindowZoomButton; button++) {
    [self standardWindowButton:button].hidden = YES;
  }
}

- (void)fn_makeKeyAndOrderFront:(id)sender {
  [self fn_float];
  [self fn_makeKeyAndOrderFront:sender];
}

- (void)fn_orderFrontRegardless {
  [self fn_float];
  [self fn_orderFrontRegardless];
}
@end

static BOOL hasOnlyCommand(NSEvent *event) {
  NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
  return (flags & ~NSEventModifierFlagCapsLock) == NSEventModifierFlagCommand;
}

// The app may not become the default app for a kind of link, such as obsidian://.
static OSStatus keepDefaultHandler(CFStringRef scheme, CFStringRef bundleID) {
  return noErr;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement;
  const void *original;
} interposed[] = {
    {(const void *)keepDefaultHandler, (const void *)LSSetDefaultHandlerForURLScheme},
};
#pragma clang diagnostic pop

// Without its own data folder the app would open the data of the normal
// Obsidian, so it starts itself again with one when it was started without.
static void useOwnDataFolder(void) {
  for (NSString *argument in NSProcessInfo.processInfo.arguments) {
    if ([argument hasPrefix:@"--user-data-dir="]) {
      return;
    }
  }
  NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/notes-obsidian"];
  NSString *option = [@"--user-data-dir=" stringByAppendingString:folder];
  const char *path = NSBundle.mainBundle.executablePath.fileSystemRepresentation;
  execl(path, path, option.fileSystemRepresentation, "--use-mock-keychain", NULL);
  _exit(1);
}

__attribute__((constructor)) static void start(void) {
  useOwnDataFolder();
  // Programs started by the app do not need this library.
  unsetenv("DYLD_INSERT_LIBRARIES");

  swizzle(NSApplication.class, @selector(setActivationPolicy:), @selector(fn_setActivationPolicy:));
  swizzle(NSWindow.class, @selector(makeKeyAndOrderFront:), @selector(fn_makeKeyAndOrderFront:));
  swizzle(NSWindow.class, @selector(orderFrontRegardless), @selector(fn_orderFrontRegardless));

  [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification
                                                  object:nil
                                                   queue:nil
                                              usingBlock:^(NSNotification *note) {
                                                [(NSWindow *)note.object fn_float];
                                              }];
  [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                        handler:^NSEvent *(NSEvent *event) {
                                          NSWindow *window = event.window;
                                          if (!window.canBecomeMainWindow) {
                                            return event;
                                          }
                                          CGFloat fromTop = NSHeight(window.frame) - event.locationInWindow.y;
                                          // The first few points are left alone, they resize the window.
                                          BOOL inStrip = fromTop > kResizeEdge && fromTop < kDragStripHeight;
                                          if (!inStrip && !hasOnlyCommand(event)) {
                                            return event;
                                          }
                                          [window performWindowDragWithEvent:event];
                                          return nil;
                                        }];
}
