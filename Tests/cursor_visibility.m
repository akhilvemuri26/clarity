// Exercise the shipped gate and runtime hook without changing the real cursor.
#define main ClarityProgramMain
#import "../Sources/main.m"
#undef main
#import <assert.h>

@interface CursorTestApplication : NSObject
@property(getter=isActive) BOOL active;
@property NSWindow *keyWindow;
@property NSWindow *modalWindow;
@end
@implementation CursorTestApplication
@end
@interface CursorTestPanel : NSObject
@property(getter=isVisible) BOOL visible;
@property NSResponder *firstResponder;
@property NSWindow *attachedSheet;
@end
@implementation CursorTestPanel
@end
@interface CursorTestWeb : NSView
@property NSWindow *testWindow;
@property BOOL testHidden;
- (NSWindow*)window;
@end
@implementation CursorTestWeb
- (NSWindow*)window { return self.testWindow; }
- (BOOL)isHidden { return self.testHidden; }
- (void)setHidden:(BOOL)hidden { self.testHidden=hidden; }
- (BOOL)isHiddenOrHasHiddenAncestor { return self.testHidden||self.superview.hiddenOrHasHiddenAncestor; }
@end
static NSUInteger calls;
static BOOL lastHidden;
static id lastReceiver;
static SEL lastSelector;
static void RecordCursor(id receiver,SEL selector,BOOL hidden) {
 calls++;lastHidden=hidden;lastReceiver=receiver;lastSelector=selector;
}
static void Request(BOOL requested,BOOL expected) {
 NSUInteger before=calls;
 [NSCursor setHiddenUntilMouseMoves:requested];
 if(calls!=before+1||lastHidden!=expected)fprintf(stderr,"request %lu: expected %d, got %d\n",(unsigned long)calls,expected,lastHidden);
 assert(calls==before+1&&lastHidden==expected);
 assert(lastReceiver==NSCursor.class&&lastSelector==@selector(setHiddenUntilMouseMoves:));
}
int main(void) { @autoreleasepool {
 NSApplication *savedApp=NSApp;
 CursorTestApplication *application=[CursorTestApplication new];
 App *app=[App new];CursorTestPanel *panel=[CursorTestPanel new];CursorTestWeb *web=[CursorTestWeb new];
 NSView *child=[NSView new];[web addSubview:child];CursorTestWeb *ancestor=[CursorTestWeb new];[ancestor addSubview:web];
 NSApp=(NSApplication*)application;
 app.panel=(NSPanel*)panel;app.web=(WKWebView*)web;web.testWindow=app.panel;
 application.active=YES;application.keyWindow=app.panel;panel.visible=YES;panel.firstResponder=web;
 Method method=class_getClassMethod(NSCursor.class,@selector(setHiddenUntilMouseMoves:));
 IMP systemImplementation=method_setImplementation(method,(IMP)RecordCursor);
 InstallClarityCursorVisibility(app);
 assert(originalCursorHidden==RecordCursor);
 IMP installed=method_getImplementation(method);InstallClarityCursorVisibility(app);
 assert(method_getImplementation(method)==installed&&originalCursorHidden==RecordCursor);
 Request(YES,NO);Request(NO,NO);Request(YES,NO);
 // A later main-queue turn models WebKit IPC arriving after the key event.
 __block BOOL delayed=NO;
 dispatch_async(dispatch_get_main_queue(),^{Request(YES,NO);delayed=YES;});
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:2];
 while(!delayed&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:deadline];
 assert(delayed);
 panel.firstResponder=child;Request(YES,NO);
 panel.firstResponder=[NSResponder new];Request(YES,YES);panel.firstResponder=web;
 application.active=NO;Request(YES,YES);application.active=YES;
 application.keyWindow=nil;Request(YES,YES);application.keyWindow=app.panel;
 panel.visible=NO;Request(YES,YES);panel.visible=YES;
 app.compact=YES;Request(YES,YES);app.compact=NO;
 web.hidden=YES;Request(YES,YES);web.hidden=NO;
 ancestor.hidden=YES;Request(YES,YES);ancestor.hidden=NO;
 web.testWindow=nil;Request(YES,YES);web.testWindow=app.panel;
 app.capturing=YES;Request(YES,YES);app.capturing=NO;
 app.autoHidden=YES;Request(YES,YES);app.autoHidden=NO;
 app.pendingSubmission=@{};Request(YES,YES);app.pendingSubmission=nil;
 panel.attachedSheet=(NSWindow*)[NSObject new];Request(YES,YES);panel.attachedSheet=nil;
 application.modalWindow=(NSWindow*)[NSObject new];Request(YES,YES);application.modalWindow=app.panel;Request(YES,NO);application.modalWindow=nil;
 // The owner must not be retained by the hook.
 __weak App *weakOwner=app;cursorVisibilityOwner=nil;Request(YES,YES);cursorVisibilityOwner=app;
 dispatch_semaphore_t finished=dispatch_semaphore_create(0);
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{assert(!NSThread.isMainThread);Request(YES,YES);dispatch_semaphore_signal(finished);});
 assert(dispatch_semaphore_wait(finished,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))==0);
 Request(YES,NO);
 app=nil;assert(!weakOwner);Request(YES,YES);Request(NO,NO);
 method_setImplementation(method,systemImplementation);NSApp=savedApp;
 puts("cursor visibility: interception, delayed/repeated requests, scope boundaries, weak ownership, off-main forwarding, idempotent installation passed");
 }return 0;
}
