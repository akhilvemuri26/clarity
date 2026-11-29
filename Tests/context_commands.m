// Native commands operate only on an injected synthetic pack. No capture, auth, or model request.
#define main ClarityProgramMain
#import "../Sources/main.m"
#undef main
#import <assert.h>

@interface CommandClient : ProviderClient
@property NSString *selectedMode;
@property NSUInteger modelRequests;
@property NSUInteger cancellations;
@property NSUInteger resets;
@end
@implementation CommandClient
- (void)setContextOverride:(NSString*)mode { self.selectedMode=mode; }
- (NSDictionary*)contextStatus { return @{@"mode":self.selectedMode?:@"auto",@"message":@"Context: auto. Synthetic background available."}; }
- (void)resetContext { self.resets++; }
- (void)cancel { self.cancellations++; }
- (void)startWithSettings:(NSDictionary*)settings key:(NSString*)key text:(NSString*)text language:(NSString*)language mode:(NSString*)mode image:(NSString*)image ocr:(NSString*)ocr requestID:(NSString*)rid event:(ProviderClientEvent)event { self.modelRequests++; }
@end
@interface CommandApp : App
@property NSMutableArray *events;
@property NSUInteger acquisitions;
@property NSUInteger settingsReads;
@property NSUInteger keyReads;
@property NSArray *fixtureAccounts;
@end
@implementation CommandApp
- (void)emit:(NSString*)type data:(NSDictionary*)data { [self.events addObject:@{@"type":type,@"payload":data?:@{}}]; }
- (NSDictionary*)settings { self.settingsReads++;return @{}; }
- (NSDictionary *)connectionSnapshot {return @{@"connected":@NO,@"accounts":self.fixtureAccounts?:@[],@"label":@"Synthetic account"};}
- (NSString*)key { self.keyReads++;return @""; }
- (void)captureDisplay:(CGDirectDisplayID)display generation:(NSUInteger)generation completion:(void(^)(NSImage*,NSString*))completion { self.acquisitions++; }
@end
static NSDictionary *CommandRequest(NSString *text){return @{@"requestId":NSUUID.UUID.UUIDString,@"text":text,@"language":@"Python",@"mode":@"fast"};}
static NSString *LastMessage(CommandApp *app){return app.events.lastObject[@"payload"][@"message"]?:@"";}
// Keep the guard regression safe even if the guard is accidentally removed:
// any authentication singleton access returns nil rather than touching Keychain.
static NSUInteger forbiddenAuthReads;
static id NoAuthenticationAccess(id receiver,SEL selector){forbiddenAuthReads++;return nil;}
int main(void){@autoreleasepool{
 NSApplicationLoad();
 NSArray *catalog=@[@{@"slug":@"text-only",@"input_modalities":@[@"text"]},@{@"slug":@"fast-compatible",@"input_modalities":@[@"text",@"image"],@"supported_reasoning_efforts":@[@"low"]},@{@"slug":@"think-compatible",@"input_modalities":@[@"image"],@"supported_reasoning_efforts":@[@"high"]}];
 NSDictionary *repair=ReconciledChatGPTModels(catalog,@{@"chatgptFastModel":@"removed",@"chatgptThinkModel":@"text-only"});
 assert([repair[@"chatgptFastModel"] isEqual:@"fast-compatible"]&&[repair[@"chatgptThinkModel"] isEqual:@"think-compatible"]);
 assert([ReconciledChatGPTModels(catalog,repair) isEqual:repair]);
 assert(!ReconciledChatGPTModels(@[catalog[1]],repair)[@"chatgptThinkModel"]);

 NSString *root=[NSTemporaryDirectory()stringByAppendingPathComponent:[@"clarity-command-tests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
 @try {
  CommandApp *app=[CommandApp new];app.events=[NSMutableArray new];app.contextRoot=root;
  CommandClient *client=[[CommandClient alloc]initWithContextRoot:root];app.client=client;
  [app handleContextCommand:@"/context"];assert([LastMessage(app)containsString:@"Synthetic background"]);
  // WKWebView preserves JSON booleans versus numbers; the renderer requires ok === true.
  id ok=app.events.lastObject[@"payload"][@"ok"];assert(CFGetTypeID((__bridge CFTypeRef)ok)==CFBooleanGetTypeID()&&[ok boolValue]);
  for(NSString *mode in @[@"auto",@"proplane",@"coding",@"design"]){[app handleContextCommand:[@"/context "stringByAppendingString:mode]];assert([client.selectedMode isEqual:mode]);assert([LastMessage(app)containsString:mode]);}
  for(id invalid in @[@"/context unknown",@"/context design extra",@"/context add coding text",@"/context add proplane",@42]){[app handleContextCommand:invalid];assert([app.events.lastObject[@"payload"][@"error"]boolValue]);assert([client.selectedMode isEqual:@"design"]);}
  ok=app.events.lastObject[@"payload"][@"ok"];assert(CFGetTypeID((__bridge CFTypeRef)ok)==CFBooleanGetTypeID()&&![ok boolValue]);
  [app handleContextCommand:@"/context add proplane Explicit synthetic project background.\nSecond evidence line."];
  assert([LastMessage(app)containsString:@"future applicable questions to your selected provider"]);assert([LastMessage(app)containsString:@"No screenshot or model request"]);
  NSError *error=nil;ContextStore *store=[[ContextStore alloc]initWithRoot:root];NSArray *saved=[store listWithError:&error];assert(saved&&saved.count==1&&!error);
  // Busy commands must neither switch modes nor save a note.
  app.requestActive=YES;[app handleContextCommand:@"/context coding"];assert([client.selectedMode isEqual:@"design"]);assert([LastMessage(app)containsString:@"Stop the current"]);
  [app handleContextCommand:@"/context add design Rejected while busy"];assert([store listWithError:&error].count==1);app.requestActive=NO;
  // Direct native submit paths cannot bypass local command handling and trigger capture/auth.
  for(NSString *command in @[@"/context coding",@"/context",@"/context add design Synthetic round rubric",@"/context\ninvalid"]){[app submitRequest:CommandRequest(command)];assert([app.events.lastObject[@"type"]isEqual:@"done"]);}
  assert([store listWithError:&error].count==2);assert([client.selectedMode isEqual:@"coding"]);
  for(NSString *alias in @[@"/clear",@"/new"]){
   [client setContextOverride:@"design"];app.capture=@"synthetic pending attachment";app.ocr=@"synthetic OCR";
   app.pendingSubmission=CommandRequest(@"pending ordinary request");NSUInteger generation=app.captureGeneration;
   [app submitRequest:CommandRequest(alias)];assert([client.selectedMode isEqual:@"design"]);assert(!app.capture&&!app.ocr&&!app.pendingSubmission);assert(app.captureGeneration>generation);assert(!app.requestActive);
   assert([store listWithError:&error].count==2);
  }
  app.fixtureAccounts=@[@{@"id":@"synthetic-saved",@"label":@"Saved synthetic account",@"active":@YES,@"connected":@YES,@"planEnabled":@YES}];
  NSUInteger settingsBeforeMenu=app.settingsReads;NSMenu *menu=[NSMenu new];[app populateConnectionMenu:menu];
  NSMenuItem *connect=[menu itemWithTitle:@"Continue with ChatGPT"],*refresh=[menu itemWithTitle:@"Refresh ChatGPT models"],*quit=[menu itemWithTitle:@"Quit Clarity"];
  assert(connect.enabled&&connect.action==@selector(connectChatGPT:)&&!refresh.enabled&&quit.action==@selector(quit:));
  assert(menu.autoenablesItems==NO);assert(app.settingsReads==settingsBeforeMenu+1);assert(settingsBeforeMenu==0);
  assert([menu itemWithTitle:@"Saved synthetic account"].enabled);
  app.connectingChatGPT=YES;[app populateConnectionMenu:menu];
  NSMenuItem *savedAccount=[menu itemWithTitle:@"Saved synthetic account"];
  assert(!savedAccount.enabled&&[menu itemWithTitle:@"Cancel ChatGPT connection"].enabled);
  assert(![menu itemWithTitle:@"Continue with ChatGPT"].enabled&&![menu itemWithTitle:@"Refresh ChatGPT models"].enabled);
  NSUInteger resetsBeforeSwitch=client.resets,cancellationsBeforeSwitch=client.cancellations;
  Method sharedAuth=class_getClassMethod(ChatGPTAuth.class,@selector(shared));IMP originalShared=method_setImplementation(sharedAuth,(IMP)NoAuthenticationAccess);
  [app selectChatGPTAccount:savedAccount];
  assert([LastMessage(app)containsString:@"Finish or cancel"]&&forbiddenAuthReads==0);
  NSUInteger eventsBeforeExternal=app.events.count;
  [app externalSelectAccount:[NSNotification notificationWithName:@"fixture-selection" object:nil userInfo:@{@"id":@"synthetic-saved"}]];
  NSDate *drain=[NSDate dateWithTimeIntervalSinceNow:.1];while(drain.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:drain];
  assert(app.events.count==eventsBeforeExternal+1&&[LastMessage(app)containsString:@"Finish or cancel"]&&forbiddenAuthReads==0);
  assert(client.resets==resetsBeforeSwitch&&client.cancellations==cancellationsBeforeSwitch);
  method_setImplementation(sharedAuth,originalShared);app.connectingChatGPT=NO;
  assert(client.resets==2&&client.cancellations>=2);assert(app.acquisitions==0&&client.modelRequests==0&&app.settingsReads==settingsBeforeMenu+2&&app.keyReads==0);
  puts("native contexts: validated overrides/status, explicit notes/disclosure, busy rejection, direct command interception, reset/cancel/persistence; no capture/auth/model passed");
 } @finally { [NSFileManager.defaultManager removeItemAtPath:root error:nil]; }
}return 0;}
