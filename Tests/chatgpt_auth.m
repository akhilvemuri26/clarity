#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "../Sources/ChatGPTAuth.h"
#import <sys/file.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <unistd.h>
#import <fcntl.h>

@interface ChatGPTAuth (Testing)
+ (NSDictionary *)verifyIDToken:(NSString *)token jwks:(NSDictionary *)jwks clientID:(NSString *)client nonce:(NSString *)nonce now:(NSTimeInterval)now;
+ (NSDictionary *)callback:(NSURL *)url state:(NSString *)state clientID:(NSString *)client redirect:(NSString *)redirect;
+ (NSDictionary *)tokenRecord:(NSDictionary *)tokens previous:(NSDictionary *)previous identity:(NSDictionary *)identity client:(NSString *)client now:(NSTimeInterval)now;
+ (NSDictionary *)authorizationRecord:(NSDictionary *)tokens previous:(NSDictionary *)previous identity:(NSDictionary *)identity client:(NSString *)client now:(NSTimeInterval)now;
+ (NSString *)challengeForVerifier:(NSString *)verifier;
- (NSMutableDictionary *)loadState;
- (BOOL)saveState:(NSDictionary *)state;
- (int)lockState;
- (NSTimeInterval)authorizationTimeout;
- (NSDictionary *)identity:(NSString *)token discovery:(NSDictionary *)discovery client:(NSString *)client nonce:(NSString *)nonce;
- (NSDictionary *)requestJSON:(NSURL *)url fields:(NSDictionary *)fields status:(NSInteger *)status;
@end
static int checks;
static void Check(BOOL condition,NSString *message){checks++;if(!condition){fprintf(stderr,"FAIL: %s\n",message.UTF8String);exit(1);}}
static NSString *B64(NSData *d){return [[[[d base64EncodedStringWithOptions:0]stringByReplacingOccurrencesOfString:@"+" withString:@"-"]stringByReplacingOccurrencesOfString:@"/" withString:@"_"]stringByReplacingOccurrencesOfString:@"=" withString:@""];}
static NSUInteger Length(const unsigned char *bytes,NSUInteger *pos){NSUInteger n=bytes[(*pos)++];if(n&128){NSUInteger count=n&127;n=0;while(count--)n=(n<<8)|bytes[(*pos)++];}return n;}
static NSData *Integer(NSData *data,NSUInteger *pos){const unsigned char *bytes=data.bytes;Check(bytes[(*pos)++]==2,@"RSA integer");NSUInteger len=Length(bytes,pos);NSData *n=[data subdataWithRange:NSMakeRange(*pos,len)];*pos+=len;if(((const unsigned char*)n.bytes)[0]==0)n=[n subdataWithRange:NSMakeRange(1,n.length-1)];return n;}
static NSString *JWT(SecKeyRef key,NSDictionary *header,NSDictionary *claims){NSString *input=[NSString stringWithFormat:@"%@.%@",B64([NSJSONSerialization dataWithJSONObject:header options:0 error:nil]),B64([NSJSONSerialization dataWithJSONObject:claims options:0 error:nil])];CFErrorRef error=NULL;NSData *signature=CFBridgingRelease(SecKeyCreateSignature(key,kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,(__bridge CFDataRef)[input dataUsingEncoding:NSASCIIStringEncoding],&error));if(error)CFRelease(error);Check(signature!=nil,@"synthetic JWT signing");return [input stringByAppendingFormat:@".%@",B64(signature)];}

@interface MemoryAuth : ChatGPTAuth
@property NSMutableDictionary *state;
@property NSDictionary *response;
@property NSInteger responseStatus;
@property BOOL storageFails;
@property NSUInteger refreshes;
@property NSDictionary *lastFields;
@property NSDictionary *verifiedIdentity;
@property NSTimeInterval attemptTimeout;
@property BOOL useJWKS;
@property NSDictionary *jwks;
@property NSInteger jwksStatus;
@property NSUInteger verifications;
@property NSString *sharedLockPath;
@property NSMutableDictionary *sharedBox;
@end
@implementation MemoryAuth
- (NSMutableDictionary *)loadState { @synchronized(self){return [NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:(self.sharedBox?self.sharedBox[@"state"]:self.state) options:0 error:nil] options:NSJSONReadingMutableContainers error:nil];} }
- (BOOL)saveState:(NSDictionary *)state { @synchronized(self){if(self.storageFails)return NO;self.state=[NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] options:NSJSONReadingMutableContainers error:nil];if(self.sharedBox)self.sharedBox[@"state"]=self.state;return YES;} }
- (NSTimeInterval)authorizationTimeout { return self.attemptTimeout>0?self.attemptTimeout:180; }
- (NSDictionary *)identity:(NSString *)token discovery:(NSDictionary *)discovery client:(NSString *)client nonce:(NSString *)nonce { self.verifications++;return self.useJWKS?[super identity:token discovery:discovery client:client nonce:nonce]:self.verifiedIdentity; }
- (int)lockState {if(self.sharedLockPath){int fd=open(self.sharedLockPath.fileSystemRepresentation,O_RDWR|O_CREAT,0600);flock(fd,LOCK_EX);return fd;}char path[]="/tmp/clarity-auth-test-XXXXXX";int fd=mkstemp(path);unlink(path);flock(fd,LOCK_EX);return fd;}
- (NSDictionary *)requestJSON:(NSURL *)url fields:(NSDictionary *)fields status:(NSInteger *)status {
    if([url.path isEqual:@"/.well-known/openid-configuration"]){*status=200;return @{@"issuer":@"https://auth.openai.com",@"authorization_endpoint":@"https://auth.openai.com/api/accounts/authorize",@"token_endpoint":@"https://auth.openai.com/api/accounts/oauth/token",@"jwks_uri":@"https://auth.openai.com/.well-known/jwks.json",@"revocation_endpoint":@"https://auth.openai.com/oauth/revoke"};}
    if([url.path isEqual:@"/.well-known/jwks.json"]){*status=self.jwksStatus;return self.jwks;}
    self.lastFields=fields;self.refreshes++;*status=self.responseStatus;return self.response;
}
@end
static void Wait(BOOL (^done)(void)){NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];while(!done()&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];Check(done(),@"async completion delivered");}
static NSDictionary *Query(NSURL *url){NSMutableDictionary *d=[NSMutableDictionary dictionary];for(NSURLQueryItem *q in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems)d[q.name]=q.value;return d;}
static NSInteger SendCallback(NSURL *authorization,NSString *client){NSDictionary *params=Query(authorization);NSURLComponents *redirect=[NSURLComponents componentsWithString:params[@"redirect_uri"]];int fd=socket(AF_INET,SOCK_STREAM,0);struct sockaddr_in addr={0};addr.sin_family=AF_INET;addr.sin_len=sizeof(addr);addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);addr.sin_port=htons(redirect.port.unsignedShortValue);Check(connect(fd,(struct sockaddr*)&addr,sizeof(addr))==0,@"connect task-owned synthetic callback");NSString *request=[NSString stringWithFormat:@"GET /auth/callback?state=%@&code=synthetic-code%@ HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",params[@"state"],client?[@"&client_id=" stringByAppendingString:client]:@""];NSData *data=[request dataUsingEncoding:NSASCIIStringEncoding];Check(send(fd,data.bytes,data.length,0)==(ssize_t)data.length,@"send bounded synthetic callback");close(fd);return redirect.port.integerValue;}
int main(void){@autoreleasepool{
    Check([[ChatGPTAuth challengeForVerifier:@"dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"] isEqual:@"E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"],@"RFC7636 S256 vector");
    CFErrorRef error=NULL;SecKeyRef key=SecKeyCreateRandomKey((__bridge CFDictionaryRef)@{(__bridge id)kSecAttrKeyType:(__bridge id)kSecAttrKeyTypeRSA,(__bridge id)kSecAttrKeySizeInBits:@2048},&error);Check(key!=NULL,@"ephemeral RSA key generated");if(error)CFRelease(error);
    SecKeyRef pub=SecKeyCopyPublicKey(key);NSData *der=CFBridgingRelease(SecKeyCopyExternalRepresentation(pub,NULL));CFRelease(pub);NSUInteger pos=1;Length(der.bytes,&pos);NSData *n=Integer(der,&pos),*e=Integer(der,&pos);
    NSDictionary *jwk=@{@"kid":@"test",@"kty":@"RSA",@"alg":@"RS256",@"use":@"sig",@"n":B64(n),@"e":B64(e)};NSDictionary *jwks=@{@"keys":@[jwk]};NSDictionary *header=@{@"alg":@"RS256",@"kid":@"test"};
    NSDictionary *claims=@{@"iss":@"https://auth.openai.com",@"aud":@"oaiapp_test",@"sub":@"synthetic-subject",@"iat":@900,@"exp":@1100,@"nonce":@"expected",@"email":@"synthetic@example.invalid"};NSString *token=JWT(key,header,claims);
    Check([ChatGPTAuth verifyIDToken:token jwks:jwks clientID:@"oaiapp_test" nonce:@"expected" now:1000]!=nil,@"valid synthetic JWT accepted");
    for(NSString *field in @[@"iss",@"aud",@"nonce",@"exp",@"iat",@"nbf"]){NSMutableDictionary *bad=[claims mutableCopy];bad[field]=[@{@"exp":@800,@"iat":@1200,@"nbf":@1200} objectForKey:field]?:@"wrong";Check(![ChatGPTAuth verifyIDToken:JWT(key,header,bad) jwks:jwks clientID:@"oaiapp_test" nonce:@"expected" now:1000],[NSString stringWithFormat:@"reject invalid %@",field]);}
    Check(![ChatGPTAuth verifyIDToken:[token stringByAppendingString:@"x"] jwks:jwks clientID:@"oaiapp_test" nonce:@"expected" now:1000],@"reject bad signature");
    Check(![ChatGPTAuth verifyIDToken:JWT(key,@{@"alg":@"none",@"kid":@"test"},claims) jwks:jwks clientID:@"oaiapp_test" nonce:@"expected" now:1000],@"reject algorithm confusion");
    Check(![ChatGPTAuth verifyIDToken:token jwks:@{@"keys":@[jwk,jwk]} clientID:@"oaiapp_test" nonce:@"expected" now:1000],@"reject ambiguous keys");
    NSString *redirect=@"http://127.0.0.1:54321/auth/callback";
    NSDictionary *(^callback)(NSString *,NSString *)=^NSDictionary *(NSString *query,NSString *client){return [ChatGPTAuth callback:[NSURL URLWithString:[redirect stringByAppendingFormat:@"?%@",query]] state:@"state" clientID:client redirect:redirect];};
    Check(callback(@"state=state&code=abc&client_id=oaiapp_test",nil)!=nil,@"new issued registration accepted");
    Check(callback(@"state=state&code=abc",@"oaiapp_test")!=nil,@"returning callback may omit client ID");
    for(NSString *bad in @[@"state=wrong&code=abc&client_id=oaiapp_test",@"state=state&state=state&code=abc&client_id=oaiapp_test",@"state=state&code=abc",@"state=state&error=access_denied&code=abc&client_id=oaiapp_test",@"state=state&code=abc&client_id=dynamic_agent_client"]){Check(!callback(bad,nil),@"reject unsafe callback");}
    Check(!callback(@"state=state&code=abc&client_id=oaiapp_other",@"oaiapp_test"),@"reject changed registration ID");
    Check(![ChatGPTAuth callback:[NSURL URLWithString:@"http://localhost:54321/auth/callback?state=state&code=abc&client_id=oaiapp_test"] state:@"state" clientID:nil redirect:redirect],@"reject changed redirect host");
    NSDictionary *tokens=@{@"access_token":@"synthetic-access",@"refresh_token":@"synthetic-refresh",@"token_type":@"Bearer",@"expires_in":@3600,@"scope":@"openid resource.invoke chatgpt.tokens.use.direct"};
    NSDictionary *record=[ChatGPTAuth tokenRecord:tokens previous:nil identity:claims client:@"oaiapp_test" now:1000];Check([record[@"expires_at"] isEqual:@4600],@"expiry persisted with rotated credentials");
    NSMutableDictionary *wrongSubject=[claims mutableCopy];wrongSubject[@"sub"]=@"another-subject";Check(![ChatGPTAuth tokenRecord:tokens previous:record identity:wrongSubject client:@"oaiapp_test" now:1000],@"identity mismatch cannot replace registration");
    NSMutableDictionary *noScopes=[tokens mutableCopy];[noScopes removeObjectForKey:@"scope"];
    Check(![ChatGPTAuth authorizationRecord:noScopes previous:record identity:claims client:@"oaiapp_test" now:1000],@"reauthorization cannot inherit missing granted scopes");
    Check([ChatGPTAuth tokenRecord:noScopes previous:record identity:nil client:@"oaiapp_test" now:1000]!=nil,@"refresh may retain unchanged grant");
    NSMutableDictionary *early=[tokens mutableCopy];early[@"earliest_refresh_at"]=@"invalid";Check(![ChatGPTAuth tokenRecord:early previous:record identity:nil client:@"oaiapp_test" now:1000],@"reject malformed refresh schedule");
    NSMutableDictionary *missing=[tokens mutableCopy];[missing removeObjectForKey:@"refresh_token"];Check(![ChatGPTAuth tokenRecord:missing previous:nil identity:claims client:@"oaiapp_test" now:1000],@"reject incomplete token set");
    MemoryAuth *auth=[MemoryAuth new];auth.state=[@{@"host":@"urn:uuid:synthetic",@"active":@"oaiapp_test",@"records":@{@"oaiapp_test":record}} mutableCopy];auth.response=tokens;auth.responseStatus=200;
    __block BOOL done=NO;[auth withAccessToken:^(NSString *access,NSString *client,NSString *failure){Check(!failure&&[access isEqual:@"synthetic-access"]&&[client isEqual:@"oaiapp_test"],@"refresh returns access and matching client");done=YES;}];Wait(^BOOL{return done;});
    Check(auth.refreshes==1&&[auth.lastFields[@"grant_type"] isEqual:@"refresh_token"]&&!auth.lastFields[@"scope"],@"refresh uses issued client without scope override");
    Check(![auth.accounts.description containsString:@"synthetic-access"]&&![auth.accounts.description containsString:@"synthetic-refresh"],@"account listing never contains credentials");
    NSMutableDictionary *expired=[auth.state[@"records"][@"oaiapp_test"] mutableCopy];expired[@"expires_at"]=@1;auth.state[@"records"]=@{@"oaiapp_test":expired};auth.response=@{@"error":@"invalid_grant"};auth.responseStatus=400;done=NO;
    [auth withAccessToken:^(NSString *access,NSString *client,NSString *failure){Check(!access&&failure.length>0,@"terminal refresh asks for reauthorization");done=YES;}];Wait(^BOOL{return done;});
    Check(!auth.state[@"records"][@"oaiapp_test"][@"refresh_token"]&&[auth.state[@"host"] isEqual:@"urn:uuid:synthetic"],@"terminal refresh clears tokens while preserving registration and host");
    auth.state[@"records"]=@{@"oaiapp_test":record};auth.response=@{};auth.responseStatus=503;done=NO;
    [auth withAccessToken:^(NSString *access,NSString *client,NSString *failure){Check(!access&&failure.length>0,@"temporary refresh fails safely");done=YES;}];Wait(^BOOL{return done;});Check(auth.state[@"records"][@"oaiapp_test"][@"refresh_token"]!=nil,@"temporary failure retains renewable session");
    NSMutableDictionary *soon=[record mutableCopy];soon[@"expires_at"]=@(NSDate.date.timeIntervalSince1970+30);soon[@"earliest_refresh_at"]=@(floor(NSDate.date.timeIntervalSince1970)+20);auth.state[@"records"]=@{@"oaiapp_test":soon};NSUInteger before=auth.refreshes;done=NO;
    [auth withAccessToken:^(NSString *access,NSString *client,NSString *failure){Check(access&&!failure,@"not-yet-refreshable valid access can be used");done=YES;}];Wait(^BOOL{return done;});Check(auth.refreshes==before,@"earliest refresh schedule prevents early rotation");
    auth.responseStatus=200;done=NO;[auth disconnectWithCompletion:^(NSString *failure){Check(!failure,@"revocation confirmed");done=YES;}];Wait(^BOOL{return done;});Check(![auth hasCredentials]&&[auth.activeRegistrationID isEqual:@"oaiapp_test"],@"disconnect keeps registration but clears credentials");Check([auth.lastFields[@"token_type_hint"] isEqual:@"refresh_token"],@"revoke renewable session only");
    done=NO;__block BOOL browserOpened=NO;[auth beginAuthorizationOpeningBrowser:^(NSURL *url){browserOpened=YES;Check([url.host isEqual:@"auth.openai.com"],@"authorization URL stays on issuer");Check([[auth valueForKey:@"listener"] intValue]>=0,@"callback listener starts before browser");[auth cancelAuthorization];} completion:^(NSString *failure){Check(failure.length>0,@"canceled attempt returns safe terminal error");done=YES;}];Wait(^BOOL{return done;});Check(browserOpened&&[[auth valueForKey:@"listener"] intValue]==-1,@"cancel closes owned callback listener");
    auth.storageFails=YES;[auth.state removeObjectForKey:@"host"];done=NO;[auth beginAuthorizationForNewAccountOpeningBrowser:^(NSURL *url){Check(NO,@"storage failure must not open authorization browser");} completion:^(NSString *failure){Check(failure.length>0,@"secure storage failure terminates authorization");done=YES;}];Wait(^BOOL{return done;});
    MemoryAuth *first=[MemoryAuth new];first.state=[@{@"host":@"urn:uuid:pending-test",@"records":@{}} mutableCopy];first.responseStatus=400;first.response=@{@"error":@"invalid_grant"};done=NO;
    [first beginAuthorizationForNewAccountOpeningBrowser:^(NSURL *url){Check([Query(url)[@"client_id"] isEqual:@"dynamic_agent_client"],@"first registration uses dynamic entrypoint");SendCallback(url,@"opaque-issued-client");} completion:^(NSString *failure){Check(failure.length>0,@"failed code exchange stays inactive");done=YES;}];Wait(^BOOL{return done;});
    Check([first.state[@"pending_registration"][@"client_id"] isEqual:@"opaque-issued-client"]&&!first.state[@"active"],@"issued pending ID persisted before failed exchange without activation");
    MemoryAuth *resumed=[MemoryAuth new];resumed.state=[first.state mutableCopy];resumed.responseStatus=200;NSMutableDictionary *newTokens=[tokens mutableCopy];newTokens[@"id_token"]=@"synthetic-id-token";resumed.response=newTokens;resumed.verifiedIdentity=claims;done=NO;__block NSInteger callbackPort=0;
    [resumed beginAuthorizationForNewAccountOpeningBrowser:^(NSURL *url){Check([Query(url)[@"client_id"] isEqual:@"opaque-issued-client"],@"restart reuses persisted issued ID");Check(!Query(url)[@"agent_name_hint"],@"issued reauthorization omits registration name hint");callbackPort=SendCallback(url,nil);} completion:^(NSString *failure){Check(!failure,@"verified resumed registration completes");done=YES;}];Wait(^BOOL{return done;});
    Check([resumed.activeRegistrationID isEqual:@"opaque-issued-client"]&&!resumed.state[@"pending_registration"],@"verified registration atomically replaces pending state");
    int replay=socket(AF_INET,SOCK_STREAM,0);struct sockaddr_in addr={0};addr.sin_family=AF_INET;addr.sin_len=sizeof(addr);addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);addr.sin_port=htons((uint16_t)callbackPort);Check(connect(replay,(struct sockaddr*)&addr,sizeof(addr))!=0,@"one-shot listener rejects callback replay after completion");close(replay);
    resumed.attemptTimeout=0.05;done=NO;[resumed beginAuthorizationOpeningBrowser:^(NSURL *url){Check([[resumed valueForKey:@"listener"] intValue]>=0,@"expiry test listener started");} completion:^(NSString *failure){Check([failure containsString:@"timed out"],@"expired attempt cannot complete");done=YES;}];Wait(^BOOL{return done;});Check([[resumed valueForKey:@"listener"] intValue]==-1,@"expiry closes task-owned listener");
    // Disconnect must retain invocation intent even while its serial queue is occupied.
    MemoryAuth *queued=[MemoryAuth new];NSMutableDictionary *other=[record mutableCopy];other[@"client_id"]=@"account-B";
    queued.state=[@{@"active":@"oaiapp_test",@"records":@{@"oaiapp_test":record,@"account-B":other}} mutableCopy];queued.responseStatus=200;
    dispatch_queue_t queue=[queued valueForKey:@"queue"];dispatch_suspend(queue);done=NO;
    [queued disconnectWithCompletion:^(NSString *failure){Check(!failure,@"queued original-account revocation succeeds");done=YES;}];
    Check([queued selectAccount:@"account-B" error:nil],@"switch while disconnect waits");dispatch_resume(queue);Wait(^BOOL{return done;});
    Check([queued.lastFields[@"client_id"] isEqual:@"oaiapp_test"]&&!queued.state[@"records"][@"oaiapp_test"][@"refresh_token"]&&queued.state[@"records"][@"account-B"][@"refresh_token"],@"queued disconnect revokes only invocation account");
    NSDictionary *snapshot=[queued selectionSnapshot];Check([queued selectAccount:@"oaiapp_test" error:nil]&&[queued selectAccount:@"account-B" error:nil]&&![queued isSelectionCurrent:snapshot],@"selection version rejects A B A changes");
    __block BOOL committed=NO;Check(![queued performIfSelectionCurrent:snapshot action:^{committed=YES;}]&&!committed,@"stale selection cannot commit activation");
    // Use production RSA/JWKS verification after a consumed rotating exchange.
    NSMutableDictionary *liveClaims=[claims mutableCopy];NSTimeInterval now=NSDate.date.timeIntervalSince1970;liveClaims[@"iat"]=@(floor(now)-10);liveClaims[@"exp"]=@(floor(now)+3600);
    NSMutableDictionary *rotation=[tokens mutableCopy];rotation[@"access_token"]=@"synthetic-replacement-access";rotation[@"refresh_token"]=@"synthetic-replacement-refresh";rotation[@"id_token"]=JWT(key,header,liveClaims);
    MemoryAuth *rotate=[MemoryAuth new];rotate.state=[@{@"active":@"oaiapp_test",@"records":@{@"oaiapp_test":record}} mutableCopy];rotate.response=rotation;rotate.responseStatus=200;rotate.useJWKS=YES;rotate.jwksStatus=503;rotate.jwks=jwks;done=NO;
    [rotate withAccessToken:^(NSString *access,NSString *client,NSString *failure){Check(!access&&!client&&failure.length,@"unavailable JWKS exposes no candidate token or identity");done=YES;}];Wait(^BOOL{return done;});
    NSDictionary *staged=rotate.state[@"records"][@"oaiapp_test"];
    Check(staged[@"pending_refresh"]&&!staged[@"refresh_token"]&&!staged[@"access_token"]&&!rotate.hasCredentials&&rotate.canResolveAccessToken,@"rotated candidate is durable and old consumed credentials removed");
    Check(![rotate.accounts.description containsString:@"synthetic-replacement"],@"pending credentials absent from account metadata");
    MemoryAuth *pendingDisconnect=[MemoryAuth new];pendingDisconnect.state=[rotate.state mutableCopy];pendingDisconnect.responseStatus=200;done=NO;
    [pendingDisconnect disconnectWithCompletion:^(NSString *failure){Check(!failure,@"pending rotating session can be disconnected");done=YES;}];Wait(^BOOL{return done;});
    Check([pendingDisconnect.lastFields[@"token"] isEqual:@"synthetic-replacement-refresh"]&&!pendingDisconnect.state[@"records"][@"oaiapp_test"][@"pending_refresh"],@"disconnect revokes latest candidate and clears pending credentials");
    // Two fresh instances model restart and cross-process critical section recovery.
    NSString *lockPath=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];NSMutableDictionary *box=[@{@"state":rotate.state} mutableCopy];
    MemoryAuth *recover1=[MemoryAuth new],*recover2=[MemoryAuth new];
    for(MemoryAuth *item in @[recover1,recover2]){item.sharedBox=box;item.sharedLockPath=lockPath;item.useJWKS=YES;item.jwksStatus=200;item.jwks=jwks;item.responseStatus=400;item.response=@{@"error":@"invalid_grant"};}
    __block NSUInteger recovered=0;
    for(MemoryAuth *item in @[recover1,recover2])[item withAccessToken:^(NSString *access,NSString *client,NSString *failure){Check([access isEqual:@"synthetic-replacement-access"]&&!failure,@"restart recovery validates staged replacement");recovered++;}];
    Wait(^BOOL{return recovered==2;});
    Check(recover1.refreshes+recover2.refreshes==0&&recover1.verifications+recover2.verifications==1,@"serialized recovery verifies once without replaying consumed refresh");
    Check(!box[@"state"][@"records"][@"oaiapp_test"][@"pending_refresh"],@"verified replacement atomically leaves pending stage");[[NSFileManager defaultManager] removeItemAtPath:lockPath error:nil];
    for(NSString *invalid in @[@"signature",@"subject",@"audience",@"issuer"]){
        NSMutableDictionary *badClaims=[liveClaims mutableCopy];if([invalid isEqual:@"subject"])badClaims[@"sub"]=@"different-subject";if([invalid isEqual:@"audience"])badClaims[@"aud"]=@"other-client";if([invalid isEqual:@"issuer"])badClaims[@"iss"]=@"https://invalid.example";
        NSMutableDictionary *badRotation=[rotation mutableCopy];badRotation[@"id_token"]=JWT(key,header,badClaims);if([invalid isEqual:@"signature"])badRotation[@"id_token"]=[badRotation[@"id_token"] stringByAppendingString:@"x"];
        MemoryAuth *invalidAuth=[MemoryAuth new];invalidAuth.state=[@{@"active":@"oaiapp_test",@"records":@{@"oaiapp_test":record}} mutableCopy];invalidAuth.response=badRotation;invalidAuth.responseStatus=200;invalidAuth.useJWKS=YES;invalidAuth.jwksStatus=503;invalidAuth.jwks=jwks;done=NO;
        [invalidAuth withAccessToken:^(NSString *a,NSString *c,NSString *f){Check(!a&&f.length,@"invalid candidate initially waits for JWKS");done=YES;}];Wait(^BOOL{return done;});invalidAuth.jwksStatus=200;done=NO;
        [invalidAuth withAccessToken:^(NSString *a,NSString *c,NSString *f){Check(!a&&!c&&f.length,@"invalid staged signature or identity never authorizes");done=YES;}];Wait(^BOOL{return done;});
        Check(!invalidAuth.state[@"records"][@"oaiapp_test"][@"pending_refresh"]&&!invalidAuth.hasCredentials&&invalidAuth.refreshes==1,@"invalid pending identity clears candidate without consumed-token retry");
    }
    CFRelease(key);
    printf("PASS: %d ChatGPT auth checks (synthetic keys + loopback only; no external network/browser/Keychain)\n",checks);
}return 0;}
