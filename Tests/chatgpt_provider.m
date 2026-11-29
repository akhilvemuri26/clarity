#import <Foundation/Foundation.h>
#import "../Sources/ProviderClient.h"
#import "../Sources/ChatGPTAuth.h"
static NSUInteger selectionVersion=1;
static NSString *activeID=@"fixture-a";static BOOL pendingResolvable=NO;static BOOL authorized=YES;static BOOL delayToken=NO;static void(^pendingToken)(NSString*,NSString*,NSString*);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation ChatGPTAuth
+ (instancetype)shared { static ChatGPTAuth *a;static dispatch_once_t once;dispatch_once(&once,^{a=[ChatGPTAuth new];});return a; }
- (BOOL)hasCredentials{return authorized;}
- (BOOL)canResolveAccessToken{return authorized||pendingResolvable;}
- (NSDictionary*)selectionSnapshot{return @{@"registrationID":activeID,@"selectionVersion":@(selectionVersion)};}
- (BOOL)isSelectionCurrent:(NSDictionary*)snapshot{return [snapshot isEqual:[self selectionSnapshot]];}
- (BOOL)performIfSelectionCurrent:(NSDictionary*)snapshot action:(void(^)(void))action{if(![self isSelectionCurrent:snapshot])return NO;action();return YES;}
- (NSString*)accountLabel{return @"Same display label";}
- (void)withAccessToken:(void (^)(NSString*,NSString*,NSString*))completion { if(delayToken){pendingToken=[completion copy];return;}completion(@"synthetic-oauth",activeID,nil); }
@end
#pragma clang diagnostic pop
static void Require(BOOL b,NSString *m){if(!b){fprintf(stderr,"FAIL %s\n",m.UTF8String);exit(1);}}
static NSMutableArray *requests;static NSString *responseText;static NSInteger status=200;static NSUInteger modelRequests=0;
static void(^requestHook)(NSString *stage);
static void Select(NSString *identifier){activeID=identifier;selectionVersion++;}
static void Switch(BOOL aba){Select(@"fixture-b");if(aba)Select(@"fixture-a");}
static void PumpUntil(BOOL(^done)(void)){NSDate *end=[NSDate dateWithTimeIntervalSinceNow:5];while(!done()&&end.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];Require(done(),@"synthetic callback completed");}
@interface MockProtocol:NSURLProtocol
@property BOOL stopped;
@end
@implementation MockProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest*)request{return YES;}
+ (NSURLRequest*)canonicalRequestForRequest:(NSURLRequest*)request{return request;}
- (void)startLoading {
 BOOL models=[self.request.URL.path isEqual:@"/v1/models"];
 Require([self.request.URL.absoluteString isEqual:models?@"https://api.openai.com/v1/models":@"https://api.openai.com/v1/responses"],@"OAuth endpoint is fixed");
 Require([[self.request valueForHTTPHeaderField:@"Authorization"]isEqual:@"Bearer synthetic-oauth"],@"only Clarity OAuth token sent");
 if(models){modelRequests++;}
 if(requestHook){void(^hook)(NSString*)=[requestHook copy];dispatch_sync(dispatch_get_main_queue(),^{hook(models?@"models":@"responses");});}
 if(models){
 NSHTTPURLResponse *reply=[[NSHTTPURLResponse alloc]initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type":@"application/json"}];
 [self.client URLProtocol:self didReceiveResponse:reply cacheStoragePolicy:NSURLCacheStorageNotAllowed];
 [self.client URLProtocol:self didLoadData:[@"{\"models\":[{\"visibility\":\"list\",\"slug\":\"gpt-6.1-sol\"}]}" dataUsingEncoding:NSUTF8StringEncoding]];
 [self.client URLProtocolDidFinishLoading:self];return;
 }
 NSData *data=self.request.HTTPBody;if(!data&&self.request.HTTPBodyStream){NSInputStream *stream=self.request.HTTPBodyStream;[stream open];NSMutableData *bytes=[NSMutableData data];uint8_t buffer[4096];NSInteger n;while((n=[stream read:buffer maxLength:sizeof(buffer)])>0)[bytes appendBytes:buffer length:n];[stream close];data=bytes;}
 NSDictionary *body=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];[requests addObject:body];
 NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc]initWithURL:self.request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type":status==200?@"text/event-stream":@"application/json"}];
 [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
 NSData *bytes=[responseText dataUsingEncoding:NSUTF8StringEncoding];const uint8_t *raw=bytes.bytes;for(NSUInteger i=0;i<bytes.length&&!self.stopped;i++)[self.client URLProtocol:self didLoadData:[NSData dataWithBytes:raw+i length:1]];
 if(!self.stopped)[self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading { self.stopped=YES; }
@end
// Each catalog and smoke-created client uses only the local protocol fixture.
@interface FixtureProvider:ProviderClient @end
@implementation FixtureProvider
- (instancetype)init{self=[super initWithContextRoot:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];if(self){[[self valueForKey:@"session"] invalidateAndCancel];NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;config.protocolClasses=@[MockProtocol.class];[self setValue:[NSURLSession sessionWithConfiguration:config delegate:(id)self delegateQueue:NSOperationQueue.mainQueue] forKey:@"session"];}return self;}
@end
static NSDictionary *Catalog(NSDictionary *selection){__block BOOL done=NO;__block NSDictionary *result=nil;
 [FixtureProvider chatGPTModelsForSelection:selection completion:^(NSDictionary *catalog,NSString *error){result=catalog;done=YES;}];PumpUntil(^BOOL{return done;});return result;
}
static NSDictionary *Settings(NSString *registration){return @{@"provider":@"chatgpt",@"endpoint":@"http://invalid.example/ignored",@"chatgptRegistration":registration,@"chatgptFastModel":@"gpt-6.1-sol",@"chatgptThinkModel":@"gpt-6.1-sol",@"chatgptModels":@[@{@"slug":@"gpt-6.1-sol",@"display_name":@"Fixture Sol"}]};}
static NSMutableArray *Run(ProviderClient *client,NSDictionary *settings,NSString *text,NSString *mode,NSString *image,NSString *ocr){
 NSMutableArray *events=[NSMutableArray array];__block BOOL terminal=NO;
 [client startWithSettings:settings key:@"must-not-be-used-api-key" text:text language:@"Python" mode:mode image:image ocr:ocr requestID:@"fixture" event:^(NSString *type,NSDictionary *payload){[events addObject:@{@"type":type,@"payload":payload}];if([@[@"done",@"error",@"canceled"]containsObject:type])terminal=YES;}];
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];while(!terminal&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
 Require(terminal,@"request terminates");return events;
}
static BOOL Last(NSArray *events,NSString *type){return [events.lastObject[@"type"]isEqual:type];}
int main(void){@autoreleasepool{
 requests=[NSMutableArray array];responseText=@"data: {\"type\":\"response.output_text.delta\",\"delta\":\"cafè 🧠\"}\n\ndata: {\"type\":\"response.completed\"}\n\n";
 NSArray *catalog=[ProviderClient parseChatGPTModels:[@"{\"models\":[{\"visibility\":\"list\",\"slug\":\"gpt-6.1-sol\",\"display_name\":\"Sol\"},{\"visibility\":\"hidden\",\"slug\":\"hidden\"},{\"visibility\":\"list\",\"slug\":\"gpt-6.1-sol\"}]}" dataUsingEncoding:NSUTF8StringEncoding]];
 Require(catalog.count==1&&[catalog[0][@"display_name"]isEqual:@"Sol"],@"models array visibility order dedup");
 Require(![ProviderClient parseChatGPTModels:[@"{\"data\":[]}" dataUsingEncoding:NSUTF8StringEncoding]],@"API key catalog shape rejected");
 authorized=NO;Require([ProviderClient validateSettings:Settings(activeID) key:@"api-key" mode:@"fast"]!=nil,@"API key cannot authorize plan provider");authorized=YES;
 ProviderClient *client=[[ProviderClient alloc] initWithContextRoot:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];NSURLSession *original=[client valueForKey:@"session"];[original invalidateAndCancel];NSURLSessionConfiguration *configuration=NSURLSessionConfiguration.ephemeralSessionConfiguration;configuration.protocolClasses=@[MockProtocol.class];NSURLSession *session=[NSURLSession sessionWithConfiguration:configuration delegate:(id)client delegateQueue:NSOperationQueue.mainQueue];[client setValue:session forKey:@"session"];
 NSString *image=@"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=";
 authorized=NO;pendingResolvable=YES;
 Require(!ChatGPTAuth.shared.hasCredentials&&![ProviderClient validateSettings:Settings(activeID) key:@"" mode:@"fast"],@"pending stage may resolve without advertising connected credentials");
 Require(Last(Run(client,Settings(activeID),@"pending verification retry",@"fast",nil,@""),@"done"),@"provider preflight permits staged resolver recovery to verified token");
 pendingResolvable=NO;authorized=YES;[client resetContext];
 Require(Last(Run(client,Settings(activeID),@"first original",@"fast",image,@"private OCR"),@"done"),@"Fast synthetic SSE completed");
 NSDictionary *body=requests.lastObject;Require([body[@"store"]isEqual:@NO]&&[body[@"stream"]isEqual:@YES]&&[body[@"tools"]count]==0&&[body[@"tool_choice"]isEqual:@"none"],@"tool-free storefalse streamed request");Require([body[@"reasoning"][@"effort"]isEqual:@"low"],@"Fast low effort");Require([body[@"input"][0][@"content"]count]==2,@"image passed in memory");
 Require(Last(Run(client,Settings(activeID),@"followup",@"think",nil,@""),@"done"),@"Think synthetic SSE completed");body=requests.lastObject;Require([body[@"reasoning"][@"effort"]isEqual:@"high"],@"Think high effort");NSString *text=body[@"input"][0][@"content"][0][@"text"];Require([text containsString:@"first original"]&&![text containsString:@"private OCR"]&&[body[@"input"][0][@"content"]count]==1,@"history original text only");
 activeID=@"fixture-b";Require(Last(Run(client,Settings(activeID),@"new account",@"fast",nil,@""),@"done"),@"same-label account B completes");Require(![requests.lastObject[@"input"][0][@"content"][0][@"text"]containsString:@"first original"],@"registration identity clears context even same label");
 NSUInteger count=requests.count;Require(Last(Run(client,Settings(@"fixture-a"),@"wrong identity",@"fast",nil,@""),@"error")&&requests.count==count,@"changed token identity never transmits");
 status=429;responseText=@"{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}";NSArray *events=Run(client,Settings(activeID),@"quota",@"fast",nil,@"");Require(Last(events,@"error")&&[events.lastObject[@"payload"][@"message"]containsString:@"Settings"],@"HTTP usage limit actionable");
 status=200;responseText=@"data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\ndata: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_unavailable\"}}}\n\n";Require(Last(Run(client,Settings(activeID),@"midstream failure",@"fast",nil,@""),@"error"),@"midstream quota failure not success");
 responseText=@"data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\ndata: [DONE]\n\n";Require(Last(Run(client,Settings(activeID),@"missing completion",@"fast",nil,@""),@"error"),@"DONE alone is not SIWC success");
 delayToken=YES;__block NSString *terminal=nil;[client startWithSettings:Settings(activeID) key:@"" text:@"cancel" language:@"Python" mode:@"fast" image:nil ocr:@"" event:^(NSString *type,NSDictionary *payload){if([@[@"done",@"error",@"canceled"]containsObject:type])terminal=type;}];count=requests.count;PumpUntil(^BOOL{return pendingToken!=nil;});[client cancel];pendingToken(@"synthetic-oauth",activeID,nil);Require([terminal isEqual:@"canceled"]&&count==requests.count,@"cancel pending token does not transmit");pendingToken=nil;
 delayToken=NO;Select(@"fixture-a");
 NSDictionary *snapshot=[ChatGPTAuth.shared selectionSnapshot];NSDictionary *fetched=Catalog(snapshot);
 Require([fetched[@"registrationID"] isEqual:activeID]&&[fetched[@"selection"] isEqual:snapshot]&&[fetched[@"models"] count]==1,@"catalog preserves registration and generation provenance");
 // A delayed callback for B is rejected even after returning to A, before GET.
 delayToken=YES;__block BOOL catalogEnded=NO;__block NSDictionary *delayedCatalog=nil;NSUInteger getCount=modelRequests;
 [FixtureProvider chatGPTModelsForSelection:snapshot completion:^(NSDictionary *value,NSString *error){delayedCatalog=value;catalogEnded=YES;}];
 Switch(YES);pendingToken(@"synthetic-oauth",@"fixture-b",nil);pendingToken=nil;
 Require(catalogEnded&&!delayedCatalog&&modelRequests==getCount,@"delayed B token after ABA never sends catalog GET");
 snapshot=[ChatGPTAuth.shared selectionSnapshot];catalogEnded=NO;
 [FixtureProvider chatGPTModelsForSelection:snapshot completion:^(NSDictionary *value,NSString *error){delayedCatalog=value;catalogEnded=YES;}];
 Switch(YES);pendingToken(@"synthetic-oauth",@"fixture-a",nil);pendingToken=nil;delayToken=NO;
 Require(catalogEnded&&!delayedCatalog&&modelRequests==getCount,@"delayed same-registration token after ABA is stale before GET");
 // A stable selection must retain the resolver’s real failure, with no catalog GET.
 snapshot=[ChatGPTAuth.shared selectionSnapshot];delayToken=YES;__block NSString *catalogError=nil;
 [FixtureProvider chatGPTModelsForSelection:snapshot completion:^(NSDictionary *value,NSString *error){catalogError=error;}];
 pendingToken(nil,nil,@"Reconnect fixture account.");pendingToken=nil;delayToken=NO;
 Require([catalogError isEqual:@"Reconnect fixture account."]&&modelRequests==getCount,@"catalog preserves token failure for unchanged selection");
 for(NSNumber *returnToA in @[@NO,@YES]){
  Select(@"fixture-a");snapshot=[ChatGPTAuth.shared selectionSnapshot];
  requestHook=^(NSString *stage){if([stage isEqual:@"models"])Switch(returnToA.boolValue);};
  Require(!Catalog(snapshot),@"catalog completion rejects A-B and A-B-A generation changes");requestHook=nil;
 }
 responseText=@"data: {\"type\":\"response.output_text.delta\",\"delta\":\"CLARITY_IMAGE_7\"}\n\ndata: {\"type\":\"response.completed\"}\n\n";
 Select(@"fixture-a");snapshot=[ChatGPTAuth.shared selectionSnapshot];NSMutableDictionary *smokeSettings=[Settings(activeID) mutableCopy];
 requestHook=^(NSString *stage){if([stage isEqual:@"models"]){smokeSettings[@"chatgptFastModel"]=@"changed-after-start";smokeSettings[@"chatgptThinkModel"]=@"changed-after-start";}};
 count=requests.count;NSDictionary *check=[FixtureProvider verifyChatGPTSelection:snapshot settings:smokeSettings image:image];requestHook=nil;
 Require(![check[@"error"] length]&&[check[@"results"] count]==2&&requests.count==count+2,@"stable smoke verifies both modes");
 Require([requests[count][@"model"] isEqual:@"gpt-6.1-sol"]&&[requests[count+1][@"model"] isEqual:@"gpt-6.1-sol"],@"smoke freezes both model settings before catalog GET");
 __block BOOL activated=NO;
 Require([ChatGPTAuth.shared performIfSelectionCurrent:snapshot action:^{activated=YES;}]&&activated,@"stable smoke selection permits commit");
 Switch(YES);activated=NO;
 Require(![ChatGPTAuth.shared performIfSelectionCurrent:snapshot action:^{activated=YES;}]&&!activated,@"ABA after verification rejects final activation commit");
 // Switch during catalog, Fast or Think. Exercise both A-B and A-B-A for each schedule.
 for(NSNumber *returnToA in @[@NO,@YES])for(NSNumber *stageNumber in @[@0,@1,@2]){
  Select(@"fixture-a");snapshot=[ChatGPTAuth.shared selectionSnapshot];__block NSUInteger posts=0;count=requests.count;
  requestHook=^(NSString *stage){if([stage isEqual:@"responses"])posts++;if(([stage isEqual:@"models"]&&stageNumber.unsignedIntegerValue==0)||([stage isEqual:@"responses"]&&posts==stageNumber.unsignedIntegerValue))Switch(returnToA.boolValue);};
  check=[FixtureProvider verifyChatGPTSelection:snapshot settings:Settings(@"fixture-a") image:image];requestHook=nil;
  Require([check[@"error"] length]>0&&requests.count==count+stageNumber.unsignedIntegerValue,@"account switch during catalog/Fast/Think rejects smoke and sends no later mode");
  activated=NO;Require(![ChatGPTAuth.shared performIfSelectionCurrent:snapshot action:^{activated=YES;}]&&!activated,@"failed smoke cannot activate another selection");
 }
 [session invalidateAndCancel];puts("ChatGPT provider synthetic tests passed");return 0;
}}
