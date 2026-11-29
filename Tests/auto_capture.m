// Exercise the shipped native submission orchestration with an injected capture/provider boundary.
// No real screen image, permission prompt, endpoint or GUI interaction is used.
#define main ClarityProgramMain
#import "../Sources/main.m"
#undef main
#import <assert.h>

@interface RecordingClient : ProviderClient
@property NSMutableArray *requests;
@property NSMutableArray *events;
@end
@implementation RecordingClient
- (instancetype)init { if((self=[super initWithContextRoot:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]]))_requests=[NSMutableArray new];return self; }
- (void)startWithSettings:(NSDictionary*)settings key:(NSString*)key text:(NSString*)text language:(NSString*)language mode:(NSString*)mode image:(NSString*)image ocr:(NSString*)ocr requestID:(NSString*)rid event:(ProviderClientEvent)event {
 NSDictionary *disclosure=self.events.lastObject;if(image){assert([disclosure[@"type"]isEqual:@"requestCapture"]);assert([disclosure[@"payload"][@"id"]isEqual:rid]);assert([disclosure[@"payload"][@"dataURL"]isEqual:image]);assert([disclosure[@"payload"][@"ocrOnly"]boolValue]==[settings[@"provider"]isEqual:@"ollama"]);}else{assert(![disclosure[@"type"]isEqual:@"requestCapture"]);}
 [self.requests addObject:@{@"text":text,@"mode":mode,@"image":image?:@"",@"id":rid,@"provider":settings[@"provider"],@"meetingContext":settings[@"meetingContext"]?:@"",@"meetingContextRequired":settings[@"meetingContextRequired"]?:@NO}];event(@"started",@{@"id":rid});event(@"done",@{@"id":rid,@"text":@"synthetic answer"});
}
@end
@interface CaptureTestApp : App
@property NSMutableArray *events;
@property NSUInteger acquisitions;
@property NSUInteger preparations;
@property NSDictionary *testSettings;
@property NSString *testKey;
@property NSString *speechSnapshot;
@property NSString *speechOnSettings;
@property NSUInteger snapshotReads;
@property(copy) void(^captureCompletion)(NSImage*,NSString*);
@end
@implementation CaptureTestApp
- (NSString*)recentMeetingContext {self.snapshotReads++;return [self.speechSnapshot copy]?:@"";}
- (NSDictionary*)settings { if(self.speechOnSettings)self.speechSnapshot=self.speechOnSettings;return self.testSettings?:@{@"provider":@"ollama",@"endpoint":@"http://localhost:11434/api/chat",@"fastModel":@"fast",@"thinkModel":@"think",@"ollamaThink":@NO}; }
- (NSString*)key { return self.testKey?:@""; }
- (void)emit:(NSString*)type data:(NSDictionary*)data { [self.events addObject:@{@"type":type,@"payload":data?:@{}}]; }
- (void)captureDisplay:(CGDirectDisplayID)display generation:(NSUInteger)generation completion:(void(^)(NSImage*,NSString*))completion { self.acquisitions++;self.captureCompletion=completion; }
- (NSDictionary*)prepareImage:(NSImage*)image { @synchronized(self){self.preparations++;return @{@"dataURL":[NSString stringWithFormat:@"data:image/jpeg;base64,screen%lu",(unsigned long)self.preparations],@"ocr":@"synthetic OCR only"};} }
@end
static NSDictionary *Request(NSString *rid,NSString *mode){return @{@"requestId":rid,@"text":@"synthetic coding question",@"language":@"Python",@"mode":mode};}
static void Drain(void){NSDate *end=[NSDate dateWithTimeIntervalSinceNow:0.15];while([end timeIntervalSinceNow]>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:end];}
int main(void){@autoreleasepool{
 NSApplicationLoad();CaptureTestApp *app=[CaptureTestApp new];app.events=[NSMutableArray new];RecordingClient *client=[RecordingClient new];app.client=client;client.events=app.events;
 [app submitRequest:Request(@"one",@"fast")];assert(app.pendingSubmission&&app.acquisitions==1);assert(client.requests.count==0);app.captureCompletion([NSImage new],nil);Drain();assert(client.requests.count==1);assert([client.requests[0][@"mode"]isEqual:@"fast"]);assert(!app.pendingSubmission);
 [app submitRequest:Request(@"two",@"think")];assert(app.acquisitions==2);app.captureCompletion([NSImage new],nil);Drain();assert(client.requests.count==2);assert(![client.requests[0][@"image"]isEqual:client.requests[1][@"image"]]);assert([client.requests[1][@"mode"]isEqual:@"think"]);
 app.capture=@"data:image/jpeg;base64,manual";app.ocr=@"manual OCR";[app submitRequest:Request(@"manual",@"fast")];assert(client.requests.count==3&&app.acquisitions==2);assert([client.requests[2][@"image"]isEqual:@"data:image/jpeg;base64,manual"]);assert(!app.capture);
 [app submitRequest:Request(@"after-manual",@"fast")];assert(app.acquisitions==3);[app cancelPendingCapture];assert(!app.pendingSubmission);app.captureCompletion([NSImage new],nil);Drain();assert(client.requests.count==3);assert([app.events.lastObject[@"type"]isEqual:@"canceled"]);
 [app submitRequest:Request(@"denied",@"fast")];app.captureCompletion(nil,@"Permission denied — no message sent.");Drain();assert(!app.pendingSubmission&&client.requests.count==3);assert([app.events.lastObject[@"type"]isEqual:@"error"]);assert([app.events.lastObject[@"payload"][@"id"]isEqual:@"denied"]);
 app.testSettings=@{@"provider":@"openai",@"endpoint":@"https://api.openai.com/v1/responses"};NSUInteger before=app.acquisitions;app.capture=@"data:image/jpeg;base64,keep-manual";[app submitRequest:Request(@"no-key",@"fast")];assert(app.acquisitions==before&&client.requests.count==3);assert(app.capture);assert([app.events.lastObject[@"type"]isEqual:@"error"]);
 // Supported hot configuration changes must drive disclosure from the actual send snapshot.
 app.testKey=@"synthetic-test-key";
 for(NSString *provider in @[@"openai",@"ollama"]){
  app.testSettings=@{@"provider":provider,@"endpoint":[provider isEqual:@"ollama"]?@"http://localhost:11434/api/chat":@"https://api.openai.com/v1/responses",@"fastModel":@"fast",@"thinkModel":@"think",@"ollamaThink":@NO};
  [app.events removeAllObjects];app.capture=@"data:image/jpeg;base64,hot-manual";app.ocr=@"hot OCR";NSString *rid=[@"hot-" stringByAppendingString:provider];[app submitRequest:Request(rid,@"fast")];
  assert([app.events[0][@"type"]isEqual:@"settings"]);assert([app.events[0][@"payload"][@"provider"]isEqual:provider]);
  NSUInteger count=0;for(NSDictionary *event in app.events)if([event[@"type"]isEqual:@"requestCapture"]){count++;assert([event[@"payload"][@"source"]isEqual:@"manual"]);assert([event[@"payload"][@"id"]isEqual:rid]);assert([event[@"payload"][@"ocrOnly"]boolValue]==[provider isEqual:@"ollama"]);}
  assert(count==1);assert([client.requests.lastObject[@"provider"]isEqual:provider]);assert(app.acquisitions==before);assert(!app.capture);
 }
 [client setContextOverride:@"interview"];app.capture=nil;app.ocr=nil;NSUInteger textBefore=app.acquisitions;NSUInteger requestBefore=client.requests.count;
 [app submitRequest:Request(@"behavioral-text",@"fast")];assert(app.acquisitions==textBefore&&client.requests.count==requestBefore+1);assert([client.requests.lastObject[@"image"]isEqual:@""]);
 app.capture=@"data:image/jpeg;base64,behavioral-manual";app.ocr=@"explicit region";[app submitRequest:Request(@"behavioral-region",@"fast")];assert(app.acquisitions==textBefore);assert([client.requests.lastObject[@"image"]isEqual:@"data:image/jpeg;base64,behavioral-manual"]);
 [app newSession];assert([[[client contextStatus]objectForKey:@"mode"]isEqual:@"interview"]);assert(!app.capture&&!app.ocr);
 // Every Send freezes recent speech before settings and asynchronous capture.
 app.speechSnapshot=@"First sentence. Second sentence.";app.speechOnSettings=@"AFTER_SETTINGS";NSUInteger reads=app.snapshotReads;
 [app submitRequest:Request(@"speech-text",@"fast")];assert(app.snapshotReads==reads+1);assert([client.requests.lastObject[@"meetingContext"] containsString:@"First sentence. Second sentence."]);assert(![client.requests.lastObject[@"meetingContext"] containsString:@"AFTER_SETTINGS"]);
 assert([client.requests.lastObject[@"text"] isEqual:Request(@"speech-text",@"fast")[@"text"]]);app.speechOnSettings=nil;
 // Only the real provider can disclose inclusion, after optional speech fits its actual budget.
 for(NSDictionary *event in app.events)assert(![event[@"type"] isEqual:@"requestAudioContext"]);
 [client setContextOverride:@"coding"];app.speechSnapshot=@"BEFORE_CAPTURE";reads=app.snapshotReads;
 [app submitRequest:Request(@"speech-capture",@"fast")];assert([app.pendingSubmission[@"meetingContext"] containsString:@"BEFORE_CAPTURE"]);app.speechSnapshot=@"AFTER_CAPTURE";app.captureCompletion([NSImage new],nil);Drain();assert(app.snapshotReads==reads+1);assert([client.requests.lastObject[@"meetingContext"] containsString:@"BEFORE_CAPTURE"]);assert(![client.requests.lastObject[@"meetingContext"] containsString:@"AFTER_CAPTURE"]);
 [client setContextOverride:@"interview"];app.speechSnapshot=@"What would you design for this requirement?";
 NSMutableDictionary *empty=[Request(@"speech-only",@"fast") mutableCopy];empty[@"text"]=@"";NSUInteger captures=app.acquisitions;
 [app submitRequest:empty];assert([client.requests.lastObject[@"text"] containsString:@"answer the latest question"]);assert([client.requests.lastObject[@"meetingContext"] containsString:app.speechSnapshot]);assert([client.requests.lastObject[@"meetingContextRequired"] boolValue]);assert(app.acquisitions==captures);
 app.speechSnapshot=[[@"old " stringByPaddingToLength:7000 withString:@"word " startingAtIndex:0] stringByAppendingString:@"LATEST"];
 NSMutableDictionary *large=[Request(@"speech-budget",@"fast") mutableCopy];NSString *typed=[@"t" stringByPaddingToLength:59800 withString:@"t" startingAtIndex:0];large[@"text"]=typed;
 [app submitRequest:large];NSString *bounded=client.requests.lastObject[@"text"];assert([bounded isEqual:typed]&&[client.requests.lastObject[@"meetingContext"] length]<=6000&&[client.requests.lastObject[@"meetingContext"] hasSuffix:@"LATEST"]);
 large[@"text"]=[typed stringByPaddingToLength:60000 withString:@"t" startingAtIndex:0];[app submitRequest:large];assert([client.requests.lastObject[@"text"] isEqual:large[@"text"]]);
 reads=app.snapshotReads;NSMutableDictionary *local=[Request(@"local-no-audio",@"fast") mutableCopy];local[@"text"]=@"/context";[app submitRequest:local];local[@"text"]=@"/clear";[app submitRequest:local];assert(app.snapshotReads==reads);
 app.speechSnapshot=@"";NSUInteger prior=client.requests.count;empty[@"requestId"]=@"expired-audio";[app submitRequest:empty];assert(client.requests.count==prior&&app.acquisitions==captures);assert([app.events.lastObject[@"payload"][@"message"] containsString:@"No recent speech"]);
 puts("native auto-capture: fresh images, frozen mode, one-send manual override, cancel/late completion, permission failure, setup validation, authoritative hot-provider manual disclosure passed");
}return 0;}
