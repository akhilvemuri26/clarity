// Inject only the OS acquisition calls. No real ScreenCaptureKit or provider call.
#define main ClarityProgramMain
#import "../Sources/main.m"
#undef main
#import <assert.h>
@interface FakeDisplay:NSObject
@property CGDirectDisplayID displayID;
@end
@implementation FakeDisplay
@end
@interface FakeContent:NSObject
@property NSArray *displays;
@end
@implementation FakeContent
@end
@interface AccessApp:App
@property NSError *enumerationError;
@property NSError *screenshotError;
@property BOOL missingDisplay;
@property BOOL emptyImage;
@property BOOL delayed;
@property NSTimeInterval timeoutSeconds;
@property NSUInteger enumerationCalls;
@property NSUInteger screenshotCalls;
@property NSUInteger restorations;
@property(copy) void(^late)(SCShareableContent*,NSError*);
@end
@implementation AccessApp
- (BOOL)legacyCapturePreflight{return NO;}
- (NSTimeInterval)captureTimeout{return self.timeoutSeconds?:.04;}
- (void)shareableContent:(void(^)(SCShareableContent*,NSError*))completion {
 self.enumerationCalls++;if(self.delayed){self.late=completion;return;}
 FakeDisplay *display=[FakeDisplay new];display.displayID=[(self.panel.screen?:NSScreen.screens.firstObject).deviceDescription[@"NSScreenNumber"]unsignedIntValue];FakeContent *content=[FakeContent new];content.displays=self.missingDisplay?@[]:@[display];completion((id)content,self.enumerationError);
}
- (void)screenshotDisplay:(SCDisplay*)display completion:(void(^)(NSImage*,NSError*))completion {
 self.screenshotCalls++;NSImage *image=nil;if(!self.emptyImage){unsigned char pixel[4]={0};CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();CGContextRef context=CGBitmapContextCreate(pixel,1,1,8,4,space,kCGImageAlphaPremultipliedLast);CGImageRef cg=CGBitmapContextCreateImage(context);image=[[NSImage alloc]initWithCGImage:cg size:NSZeroSize];CGImageRelease(cg);CGContextRelease(context);CGColorSpaceRelease(space);}completion(image,self.screenshotError);
}
- (NSTimeInterval)unused{return 0;}
- (void)restoreAutomaticCapture {if(self.autoHidden)self.restorations++;[super restoreAutomaticCapture];}
- (NSDictionary*)prepareImage:(NSImage*)image {assert(!"diagnostic must not prepare/OCR image");return nil;}
- (void)startRequest:(NSDictionary*)request settings:(NSDictionary*)settings image:(NSString*)image ocr:(NSString*)ocr source:(NSString*)source {assert(!"diagnostic must not invoke provider");}
@end
static void Drain(double seconds){NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];while(end.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:end];}
static AccessApp *NewApp(void){AccessApp *app=[AccessApp new];app.panel=[[NSPanel alloc]initWithContentRect:NSMakeRect(0,0,20,20) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];return app;}
int main(void){@autoreleasepool{NSApplicationLoad();
 // Production capture waits 150ms for hiding. Normal timeout must exceed it.
 AccessApp *app=NewApp();__block NSDictionary *result=nil;app.pendingSubmission=@{@"requestId":@"mock"};NSUInteger generation=++app.captureGeneration;
 [app captureDisplay:[(app.panel.screen?:NSScreen.screens.firstObject).deviceDescription[@"NSScreenNumber"]unsignedIntValue] generation:generation completion:^(NSImage *image,NSString *error){assert(image&&!error);result=app.captureMetadata;}];Drain(.25);assert(app.enumerationCalls==1&&app.screenshotCalls==1);assert([result[@"width"]intValue]==1&&app.restorations==1);app.pendingSubmission=nil;
 for(NSNumber *code in @[@(SCStreamErrorUserDeclined),@(SCStreamErrorInternalError),@(SCStreamErrorNoCaptureSource)]){AccessApp *test=NewApp();test.enumerationError=[NSError errorWithDomain:SCStreamErrorDomain code:code.integerValue userInfo:nil];__block NSDictionary *metadata=nil;[test diagnoseScreenAccess:^(NSDictionary *value){metadata=value;}];Drain(.02);assert([metadata[@"errorCode"]isEqual:code]);assert([metadata[@"legacyPreflight"]boolValue]==NO);BOOL permission=[metadata[@"description"]containsString:@"Allow Clarity"];assert(permission==(code.integerValue==SCStreamErrorUserDeclined));assert(!test.capture&&!test.ocr&&!test.diagnosing);}
 AccessApp *success=NewApp();success.timeoutSeconds=.5;[success diagnoseScreenAccess:^(NSDictionary *value){result=value;}];Drain(.25);assert([result[@"width"]intValue]==1&&[result[@"height"]intValue]==1&&![result[@"legacyPreflight"]boolValue]);assert(!success.capture&&!success.ocr&&success.restorations==1);
 for(NSNumber *empty in @[@NO,@YES]){AccessApp *failure=NewApp();failure.timeoutSeconds=.5;failure.emptyImage=empty.boolValue;if(!empty.boolValue)failure.screenshotError=[NSError errorWithDomain:SCStreamErrorDomain code:SCStreamErrorInternalError userInfo:nil];[failure diagnoseScreenAccess:^(NSDictionary *value){result=value;}];Drain(.25);assert(!result[@"width"]&&[result[@"stage"]isEqual:@"screenshot"]&&failure.restorations==1&&!failure.autoHidden);}
 AccessApp *hiddenTimeout=NewApp();hiddenTimeout.timeoutSeconds=.04;
 [hiddenTimeout diagnoseScreenAccess:^(NSDictionary *value){result=value;}];Drain(.08);assert([result[@"stage"]isEqual:@"timeout"]&&hiddenTimeout.restorations==1&&!hiddenTimeout.autoHidden);Drain(.15);assert(hiddenTimeout.screenshotCalls==0);
 AccessApp *gone=NewApp();gone.missingDisplay=YES;[gone diagnoseScreenAccess:^(NSDictionary *value){result=value;}];Drain(.02);assert([result[@"stage"]isEqual:@"display-selection"]);
 AccessApp *timeout=NewApp();timeout.delayed=YES;__block int completions=0;[timeout diagnoseScreenAccess:^(NSDictionary *value){completions++;result=value;}];Drain(.08);assert(completions==1&&[result[@"stage"]isEqual:@"timeout"]);timeout.late(nil,nil);Drain(.03);assert(completions==1&&!timeout.diagnosing);
 AccessApp *cancel=NewApp();cancel.delayed=YES;completions=0;[cancel diagnoseScreenAccess:^(NSDictionary *value){completions++;result=value;}];cancel.diagnosticCancel();cancel.late(nil,nil);Drain(.08);assert(completions==1&&[result[@"stage"]isEqual:@"canceled"]);
 AccessApp *busy=NewApp();busy.requestActive=YES;[busy diagnoseScreenAccess:^(NSDictionary *value){result=value;}];assert([result[@"stage"]isEqual:@"busy"]&&busy.enumerationCalls==0);
 puts("screen access: false legacy preflight + real acquisition orchestration, denial classification, display loss, timeout/cancel/late callback, provider busy, diagnostic isolation passed");
}return 0;}
