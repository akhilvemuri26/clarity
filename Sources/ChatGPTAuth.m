#import "ChatGPTAuth.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <netinet/in.h>
#import <poll.h>
#import <fcntl.h>
#import <unistd.h>
#import <math.h>

static NSString *const Service = @"local.clarity.overlay.chatgpt";
static NSString *const Issuer = @"https://auth.openai.com";
static NSString *const Resource = @"https://api.openai.com/v1";
static NSString *const SignInError = @"ChatGPT sign-in could not be verified. Start Continue with ChatGPT again.";
static NSString *const NetworkError = @"ChatGPT sign-in service is unavailable. Check your connection and retry.";
static NSString *const StorageError = @"ChatGPT credentials could not be saved securely. Check Keychain access and retry.";
static NSString *const PlanError = @"ChatGPT plan usage is not enabled for this account. Continue with ChatGPT and grant plan usage permission.";

static NSString *String(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }
static NSDictionary *Dictionary(id value) { return [value isKindOfClass:NSDictionary.class] ? value : nil; }
static NSString *B64(NSData *data) { return [[[[data base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByReplacingOccurrencesOfString:@"=" withString:@""]; }
static NSData *Decode64(NSString *value) {
    if (!value.length || value.length > 32768 || [value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"] invertedSet]].location != NSNotFound) return nil;
    NSString *s = [[value stringByReplacingOccurrencesOfString:@"-" withString:@"+"] stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (s.length % 4) s = [s stringByAppendingString:@"="];
    return [[NSData alloc] initWithBase64EncodedString:s options:0];
}
static NSString *RandomValue(void) { unsigned char bytes[32]; if (SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes) != errSecSuccess) return nil; return B64([NSData dataWithBytes:bytes length:sizeof(bytes)]); }
static NSString *Challenge(NSString *verifier) { NSData *data=[verifier dataUsingEncoding:NSUTF8StringEncoding]; unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(data.bytes,(CC_LONG)data.length,digest); return B64([NSData dataWithBytes:digest length:sizeof(digest)]); }
static BOOL NumericDate(id value) { return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID() && isfinite([value doubleValue]) && floor([value doubleValue])==[value doubleValue]; }
static BOOL Endpoint(NSURL *url) { return [url.scheme isEqualToString:@"https"] && [url.host isEqualToString:@"auth.openai.com"] && (!url.port || url.port.integerValue==443) && !url.user && !url.password && !url.fragment; }
static BOOL Permitted(NSDictionary *record) { NSArray *s=record[@"scopes"]; return [s isKindOfClass:NSArray.class] && [s containsObject:@"chatgpt.tokens.use.direct"] && [s containsObject:@"resource.invoke"]; }
static NSString *Label(NSDictionary *record) {
    NSString *email=String(record[@"email"]) ?: @"ChatGPT account";
    email=[[email componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@""];
    if (email.length>120) email=[email substringToIndex:120];
    NSString *client=String(record[@"client_id"]) ?: @"";
    return [NSString stringWithFormat:@"%@ · %@",email,client.length>8 ? [client substringFromIndex:client.length-8] : client];
}
static NSString *Form(NSDictionary *fields) {
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSMutableArray *pairs=[NSMutableArray array];
    for (NSString *key in [[fields allKeys] sortedArrayUsingSelector:@selector(compare:)]) [pairs addObject:[NSString stringWithFormat:@"%@=%@",[key stringByAddingPercentEncodingWithAllowedCharacters:allowed],[fields[key] stringByAddingPercentEncodingWithAllowedCharacters:allowed]]];
    return [pairs componentsJoinedByString:@"&"];
}
static NSData *DERLength(NSUInteger n) { if(n<128){unsigned char b=n;return [NSData dataWithBytes:&b length:1];} unsigned char bytes[sizeof(NSUInteger)+1];NSUInteger count=0;while(n){bytes[sizeof(bytes)-1-count++]=n&255;n>>=8;}bytes[sizeof(bytes)-1-count]=0x80|count;return [NSData dataWithBytes:bytes+sizeof(bytes)-1-count length:count+1]; }
static NSData *DERInteger(NSData *n) { if(!n.length)return nil;NSMutableData *d=[NSMutableData data];unsigned char tag=2;[d appendBytes:&tag length:1];BOOL pad=(*(const unsigned char*)n.bytes)&0x80;[d appendData:DERLength(n.length+(pad?1:0))];if(pad){unsigned char zero=0;[d appendBytes:&zero length:1];}[d appendData:n];return d; }

/// Bounded HTTPS reader; redirects, cookies and disk caches are deliberately disabled.
@interface ChatGPTAuthHTTP : NSObject <NSURLSessionDataDelegate>
@property NSMutableData *data;
@property NSHTTPURLResponse *response;
@property dispatch_semaphore_t finished;
@property BOOL failed;
@end
@implementation ChatGPTAuthHTTP
- (instancetype)init { if((self=[super init])){_data=[NSMutableData data];_finished=dispatch_semaphore_create(0);}return self; }
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))handler { self.failed=YES;handler(nil); }
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler { self.response=(NSHTTPURLResponse*)response; if(!Endpoint(response.URL)||response.expectedContentLength>1048576){self.failed=YES;handler(NSURLSessionResponseCancel);}else handler(NSURLSessionResponseAllow); }
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data { if(self.data.length+data.length>1048576){self.failed=YES;[task cancel];}else[self.data appendData:data]; }
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error { if(error)self.failed=YES;dispatch_semaphore_signal(self.finished); }
@end

@interface ChatGPTAuth ()
@property dispatch_queue_t queue;
@property NSUInteger generation;
@property NSURLSessionTask *networkTask;
@property int listener;
@property BOOL identityServiceUnavailable;
@end

@implementation ChatGPTAuth
+ (instancetype)shared { static ChatGPTAuth *instance;static dispatch_once_t once;dispatch_once(&once,^{instance=[self new];});return instance; }
- (instancetype)init {if((self=[super init])){_queue=dispatch_queue_create("local.clarity.overlay.chatgpt.auth",DISPATCH_QUEUE_SERIAL);_listener=-1;}return self;}
- (NSMutableDictionary *)loadState {
    NSDictionary *query=@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,(__bridge id)kSecAttrService:Service,(__bridge id)kSecAttrAccount:@"oauth-state",(__bridge id)kSecReturnData:@YES,(__bridge id)kSecMatchLimit:(__bridge id)kSecMatchLimitOne};
    CFTypeRef result=NULL;OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)query,&result);
    if(status==errSecItemNotFound)return [@{@"records":@{}} mutableCopy];
    if(status!=errSecSuccess)return nil;
    NSData *data=CFBridgingRelease(result);id object=[NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    return Dictionary(object) && Dictionary(object[@"records"]) ? [object mutableCopy] : nil;
}
- (BOOL)saveState:(NSDictionary *)state {
    NSData *data=[NSJSONSerialization dataWithJSONObject:state options:0 error:nil];if(!data)return NO;
    NSDictionary *query=@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,(__bridge id)kSecAttrService:Service,(__bridge id)kSecAttrAccount:@"oauth-state"};
    OSStatus status=SecItemUpdate((__bridge CFDictionaryRef)query,(__bridge CFDictionaryRef)@{(__bridge id)kSecValueData:data});
    if(status==errSecItemNotFound){NSMutableDictionary *add=[query mutableCopy];add[(__bridge id)kSecValueData]=data;add[(__bridge id)kSecAttrAccessible]=(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;status=SecItemAdd((__bridge CFDictionaryRef)add,NULL);}return status==errSecSuccess;
}
- (int)lockState {
    NSString *parent=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Clarity"];
    NSError *error=nil;[[NSFileManager defaultManager] createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error];
    struct stat info;if(error||lstat(parent.fileSystemRepresentation,&info)||!S_ISDIR(info.st_mode)||info.st_uid!=getuid()||(info.st_mode&0077))return -1;
    NSString *path=[parent stringByAppendingPathComponent:@"chatgpt-auth.lock"];
    int fd=open(path.fileSystemRepresentation,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0600);if(fd<0)return -1;
    if(fstat(fd,&info)||!S_ISREG(info.st_mode)||info.st_uid!=getuid()||(info.st_mode&0077)||info.st_nlink!=1){close(fd);return -1;}
    NSTimeInterval deadline=NSDate.timeIntervalSinceReferenceDate+25;
    while(flock(fd,LOCK_EX|LOCK_NB)){if(NSDate.timeIntervalSinceReferenceDate>deadline){close(fd);return -1;}usleep(50000);}return fd;
}
- (NSArray<NSDictionary *> *)accounts {
    @synchronized(self){NSDictionary *state=[self loadState];NSMutableArray *items=[NSMutableArray array];for(NSString *key in [state[@"records"] allKeys]){NSDictionary *r=Dictionary(state[@"records"][key]);if(!r)continue;[items addObject:@{@"id":key,@"label":Label(r),@"active":@([state[@"active"] isEqual:key]),@"planEnabled":@(Permitted(r)),@"connected":@(String(r[@"access_token"]).length&&String(r[@"refresh_token"]).length)}];}return items;}
}
- (NSString *)accountLabel { @synchronized(self){NSDictionary *s=[self loadState];NSDictionary *r=Dictionary(s[@"records"][s[@"active"]?:@""]);return r?Label(r):@"Not signed in";} }
- (BOOL)hasCredentials { @synchronized(self){NSDictionary *s=[self loadState];NSDictionary *r=Dictionary(s[@"records"][s[@"active"]?:@""]);return Permitted(r)&&String(r[@"access_token"]).length&&String(r[@"refresh_token"]).length;} }
- (BOOL)canResolveAccessToken { @synchronized(self){NSDictionary *s=[self loadState];NSDictionary *r=Dictionary(s[@"records"][s[@"active"]?:@""]);return Permitted(r)&&((String(r[@"access_token"]).length&&String(r[@"refresh_token"]).length)||Dictionary(r[@"pending_refresh"]));} }
- (BOOL)selectAccount:(NSString *)identifier error:(NSError **)error {
    int fd=[self lockState];if(fd<0){if(error)*error=[NSError errorWithDomain:Service code:1 userInfo:@{NSLocalizedDescriptionKey:StorageError}];return NO;}
    BOOL ok=NO;@try{NSMutableDictionary *s=[self loadState];NSDictionary *r=Dictionary(s[@"records"][identifier]);if(r&&Permitted(r)&&String(r[@"subject"]).length){if(![s[@"active"] isEqual:identifier])s[@"selection_version"]=NSUUID.UUID.UUIDString;s[@"active"]=identifier;ok=[self saveState:s];}}@finally{flock(fd,LOCK_UN);close(fd);}
    if(!ok&&error)*error=[NSError errorWithDomain:Service code:2 userInfo:@{NSLocalizedDescriptionKey:@"Select a saved ChatGPT account with plan usage enabled, or continue with ChatGPT."}];return ok;
}
- (NSDictionary *)requestJSON:(NSURL *)url fields:(NSDictionary *)fields status:(NSInteger *)status {
    if(!Endpoint(url))return nil;NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if(fields){request.HTTPMethod=@"POST";[request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];request.HTTPBody=[Form(fields) dataUsingEncoding:NSUTF8StringEncoding];}
    ChatGPTAuthHTTP *reader=[ChatGPTAuthHTTP new];NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;config.HTTPCookieStorage=nil;config.URLCache=nil;config.HTTPShouldSetCookies=NO;config.timeoutIntervalForResource=22;
    NSURLSession *session=[NSURLSession sessionWithConfiguration:config delegate:reader delegateQueue:nil];NSURLSessionDataTask *task=[session dataTaskWithRequest:request];@synchronized(self){self.networkTask=task;}[task resume];
    if(dispatch_semaphore_wait(reader.finished,dispatch_time(DISPATCH_TIME_NOW,23*NSEC_PER_SEC))){[task cancel];reader.failed=YES;}
    [session invalidateAndCancel];@synchronized(self){if(self.networkTask==task)self.networkTask=nil;}
    if(status)*status=reader.failed?0:reader.response.statusCode;if(reader.failed)return nil;
    return Dictionary([NSJSONSerialization JSONObjectWithData:reader.data options:0 error:nil]);
}
- (NSDictionary *)discovery {
    NSInteger status=0;NSDictionary *d=[self requestJSON:[NSURL URLWithString:@"https://auth.openai.com/.well-known/openid-configuration"] fields:nil status:&status];
    if(status!=200||![d[@"issuer"] isEqual:Issuer])return nil;
    for(NSString *key in @[@"authorization_endpoint",@"token_endpoint",@"jwks_uri"]){NSString *s=String(d[key]);if(!s||!Endpoint([NSURL URLWithString:s]))return nil;}return d;
}

/// Internal deterministic verification seam: tests supply only synthetic keys and tokens.
+ (NSDictionary *)verifyIDToken:(NSString *)token jwks:(NSDictionary *)jwks clientID:(NSString *)client nonce:(NSString *)nonce now:(NSTimeInterval)now {
    if(!String(token)||token.length>65536)return nil;NSArray *parts=[token componentsSeparatedByString:@"."];if(parts.count!=3)return nil;
    NSData *headerData=Decode64(parts[0]),*claimsData=Decode64(parts[1]),*signature=Decode64(parts[2]);if(!headerData||!claimsData||!signature)return nil;
    NSDictionary *header=Dictionary([NSJSONSerialization JSONObjectWithData:headerData options:0 error:nil]);NSDictionary *claims=Dictionary([NSJSONSerialization JSONObjectWithData:claimsData options:0 error:nil]);
    if(![header[@"alg"] isEqual:@"RS256"]||!String(header[@"kid"]).length||header[@"crit"]||header[@"jku"]||header[@"jwk"]||!claims)return nil;
    NSArray *keys=[jwks[@"keys"] isKindOfClass:NSArray.class]?jwks[@"keys"]:@[];NSDictionary *match=nil;
    for(id candidate in keys){NSDictionary *key=Dictionary(candidate);if([key[@"kid"] isEqual:header[@"kid"]]){if(match)return nil;match=key;}}
    if(![match[@"kty"] isEqual:@"RSA"]||(match[@"alg"]&&![match[@"alg"] isEqual:@"RS256"])||(match[@"use"]&&![match[@"use"] isEqual:@"sig"]))return nil;
    NSData *n=Decode64(String(match[@"n"])),*e=Decode64(String(match[@"e"]));if(n.length<256||n.length>1024||!e.length||e.length>8||(match[@"key_ops"]&&(![match[@"key_ops"] isKindOfClass:NSArray.class]||![match[@"key_ops"] containsObject:@"verify"])))return nil;
    NSMutableData *body=[NSMutableData dataWithData:DERInteger(n)];[body appendData:DERInteger(e)];NSMutableData *der=[NSMutableData data];unsigned char seq=0x30;[der appendBytes:&seq length:1];[der appendData:DERLength(body.length)];[der appendData:body];
    SecKeyRef key=SecKeyCreateWithData((__bridge CFDataRef)der,(__bridge CFDictionaryRef)@{(__bridge id)kSecAttrKeyType:(__bridge id)kSecAttrKeyTypeRSA,(__bridge id)kSecAttrKeyClass:(__bridge id)kSecAttrKeyClassPublic},NULL);if(!key)return nil;
    NSData *signedData=[[NSString stringWithFormat:@"%@.%@",parts[0],parts[1]] dataUsingEncoding:NSASCIIStringEncoding];BOOL valid=SecKeyVerifySignature(key,kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,(__bridge CFDataRef)signedData,(__bridge CFDataRef)signature,NULL);CFRelease(key);if(!valid)return nil;
    id aud=claims[@"aud"];BOOL audience=[aud isKindOfClass:NSString.class]?[aud isEqual:client]:([aud isKindOfClass:NSArray.class]&&[aud containsObject:client]);
    if(![claims[@"iss"] isEqual:Issuer]||!audience||!String(claims[@"sub"]).length||String(claims[@"sub"]).length>1024)return nil;
    if([aud isKindOfClass:NSArray.class]&&[aud count]>1&&![claims[@"azp"] isEqual:client])return nil;
    if(claims[@"azp"]&&![claims[@"azp"] isEqual:client])return nil;
    if(!NumericDate(claims[@"exp"])||!NumericDate(claims[@"iat"]))return nil;
    double exp=[claims[@"exp"] doubleValue],iat=[claims[@"iat"] doubleValue];if(!isfinite(exp)||!isfinite(iat)||exp<=now-5||iat>now+5||exp<=iat)return nil;
    if(claims[@"nbf"]&&(!NumericDate(claims[@"nbf"])||[claims[@"nbf"] doubleValue]>now+5))return nil;
    if(nonce&&![claims[@"nonce"] isEqual:nonce])return nil;return claims;
}
+ (NSString *)challengeForVerifier:(NSString *)verifier { return Challenge(verifier); }
- (NSDictionary *)identity:(NSString *)token discovery:(NSDictionary *)discovery client:(NSString *)client nonce:(NSString *)nonce {
    NSInteger status=0;NSDictionary *jwks=[self requestJSON:[NSURL URLWithString:discovery[@"jwks_uri"]] fields:nil status:&status];
    self.identityServiceUnavailable=(status==0||status==429||status>=500);
    return status==200?[[self class] verifyIDToken:token jwks:jwks clientID:client nonce:nonce now:NSDate.date.timeIntervalSince1970]:nil;
}
+ (NSDictionary *)callback:(NSURL *)url state:(NSString *)state clientID:(NSString *)client redirect:(NSString *)redirect {
    NSURLComponents *actual=[NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO],*expected=[NSURLComponents componentsWithString:redirect];
    if(![actual.scheme isEqual:expected.scheme]||![actual.host isEqual:expected.host]||![actual.port isEqual:expected.port]||![actual.path isEqual:expected.path]||actual.fragment||actual.user||actual.password)return nil;
    NSMutableDictionary *fields=[NSMutableDictionary dictionary];for(NSURLQueryItem *q in actual.queryItems){if(fields[q.name]||!q.value)return nil;fields[q.name]=q.value;}
    if(![fields[@"state"] isEqual:state]||fields[@"error"]||!String(fields[@"code"]).length)return nil;
    NSString *issued=String(fields[@"client_id"]);if(client){if(issued&&![issued isEqual:client])return nil;issued=client;}
    if(!issued.length||[issued isEqual:@"dynamic_agent_client"]||issued.length>256||[issued rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-.~:"] invertedSet]].location!=NSNotFound)return nil;
    return @{@"code":fields[@"code"],@"client_id":issued};
}
+ (NSDictionary *)tokenRecord:(NSDictionary *)tokens previous:(NSDictionary *)previous identity:(NSDictionary *)identity client:(NSString *)client now:(NSTimeInterval)now {
    if(!String(tokens[@"access_token"]).length||!String(tokens[@"refresh_token"]).length||String(tokens[@"access_token"]).length>65536||String(tokens[@"refresh_token"]).length>65536||![tokens[@"token_type"] isEqual:@"Bearer"]||!NumericDate(tokens[@"expires_in"]))return nil;
    double lifetime=[tokens[@"expires_in"] doubleValue];if(!isfinite(lifetime)||lifetime<=0||lifetime>86400)return nil;
    if(previous&&identity&&![identity[@"sub"] isEqual:previous[@"subject"]])return nil;
    NSMutableDictionary *r=previous?[previous mutableCopy]:[NSMutableDictionary dictionary];
    if(identity){r[@"subject"]=identity[@"sub"];r[@"issuer"]=Issuer;if(String(identity[@"email"]))r[@"email"]=identity[@"email"];}
    if(!String(r[@"subject"]).length)return nil;
    if(tokens[@"scope"]){if(!String(tokens[@"scope"]))return nil;r[@"scopes"]=[[tokens[@"scope"] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];}
    if(!r[@"scopes"])return nil;r[@"access_token"]=tokens[@"access_token"];r[@"refresh_token"]=tokens[@"refresh_token"];r[@"client_id"]=client;r[@"expires_at"]=@(now+lifetime);
    if(String(tokens[@"id_token"]).length)r[@"id_token"]=tokens[@"id_token"];
    if(tokens[@"earliest_refresh_at"]){if(!NumericDate(tokens[@"earliest_refresh_at"])||[tokens[@"earliest_refresh_at"] doubleValue]<0||[tokens[@"earliest_refresh_at"] doubleValue]>now+lifetime)return nil;r[@"earliest_refresh_at"]=tokens[@"earliest_refresh_at"];}
    return r;
}
+ (NSDictionary *)authorizationRecord:(NSDictionary *)tokens previous:(NSDictionary *)previous identity:(NSDictionary *)identity client:(NSString *)client now:(NSTimeInterval)now { if(!String(tokens[@"scope"]))return nil;return [self tokenRecord:tokens previous:previous identity:identity client:client now:now]; }
- (NSTimeInterval)authorizationTimeout { return 180; }
- (BOOL)current:(NSUInteger)generation { @synchronized(self){return generation==self.generation;} }
- (void)cancelAuthorization { @synchronized(self){self.generation++;[self.networkTask cancel];if(self.listener>=0)shutdown(self.listener,SHUT_RDWR);} }
- (void)beginAuthorizationOpeningBrowser:(void (^)(NSURL *))open completion:(void (^)(NSString *))completion { [self authorizeNew:NO account:nil open:open completion:completion]; }
- (void)beginAuthorizationForNewAccountOpeningBrowser:(void (^)(NSURL *))open completion:(void (^)(NSString *))completion { [self authorizeNew:YES account:nil open:open completion:completion]; }
- (void)beginAuthorizationForAccountIdentifier:(NSString *)identifier openingBrowser:(void (^)(NSURL *))open completion:(void (^)(NSString *))completion { [self authorizeNew:NO account:identifier open:open completion:completion]; }
- (void)authorizeNew:(BOOL)newAccount account:(NSString *)identifier open:(void (^)(NSURL *))open completion:(void (^)(NSString *))completion {
    [self cancelAuthorization];NSUInteger generation;@synchronized(self){generation=self.generation;}
    dispatch_async(self.queue,^{
        NSString *failure=nil;int listener=-1;NSDictionary *pending=nil;NSString *host=nil,*pendingClient=nil;
        int lock=[self lockState];
        if(lock<0)failure=StorageError;
        else {@try{NSMutableDictionary *state=[self loadState];if(!state)failure=StorageError;else{host=String(state[@"host"]);if(!host){host=[@"urn:uuid:" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];state[@"host"]=host;if(![self saveState:state])failure=StorageError;}if(!newAccount)pending=Dictionary(state[@"records"][identifier?:state[@"active"]?:@""]);if(identifier&&!pending)failure=SignInError;NSDictionary *unverified=Dictionary(state[@"pending_registration"]);if([unverified[@"ext_agent_host_id"] isEqual:host])pendingClient=String(unverified[@"client_id"]);}}@finally{flock(lock,LOCK_UN);close(lock);}}
        NSDictionary *discovery=failure?nil:[self discovery];if(!failure&&!discovery)failure=NetworkError;
        NSString *stateValue=RandomValue(),*nonce=RandomValue(),*verifier=RandomValue();
        if(!stateValue||!nonce||!verifier)failure=SignInError;
        NSString *redirect=nil;NSString *issued=String(pending[@"client_id"]);if(!issued&&!identifier)issued=pendingClient;
        if(!failure&&[self current:generation]){
            listener=socket(AF_INET,SOCK_STREAM,0);
            struct sockaddr_in address={0};address.sin_family=AF_INET;address.sin_len=sizeof(address);address.sin_addr.s_addr=htonl(INADDR_LOOPBACK);address.sin_port=0;
            if(listener<0||bind(listener,(struct sockaddr*)&address,sizeof(address))||listen(listener,4))failure=@"Unable to start the local ChatGPT sign-in callback. Retry sign-in.";
            else{socklen_t length=sizeof(address);if(getsockname(listener,(struct sockaddr*)&address,&length))failure=SignInError;else{redirect=[NSString stringWithFormat:@"http://127.0.0.1:%u/auth/callback",ntohs(address.sin_port)];@synchronized(self){self.listener=listener;}}}
        }
        NSDictionary *callback=nil;
        if(!failure&&[self current:generation]){
            NSMutableDictionary *params=[@{@"client_id":issued?:@"dynamic_agent_client",@"ext_agent_host_id":host,@"response_type":@"code",@"redirect_uri":redirect,@"scope":@"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",@"resource":Resource,@"state":stateValue,@"nonce":nonce,@"code_challenge_method":@"S256",@"code_challenge":Challenge(verifier)} mutableCopy];
            if(!issued)params[@"agent_name_hint"]=@"Clarity";else{if(String(pending[@"id_token"]).length)params[@"id_token_hint"]=pending[@"id_token"];if(String(pending[@"email"]).length)params[@"login_hint"]=pending[@"email"];if(!Permitted(pending))params[@"prompt"]=@"consent";}
            NSURLComponents *components=[NSURLComponents componentsWithString:discovery[@"authorization_endpoint"]];components.percentEncodedQuery=Form(params);NSURL *authorizationURL=components.URL;
            dispatch_async(dispatch_get_main_queue(),^{if([self current:generation])open(authorizationURL);});
            NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+[self authorizationTimeout];
            while([self current:generation]&&NSProcessInfo.processInfo.systemUptime<deadline){
                struct pollfd waitfd={listener,POLLIN,0};int ready=poll(&waitfd,1,100);if(ready<0){failure=SignInError;break;}if(ready==0)continue;
                int client=accept(listener,NULL,NULL);if(client<0){failure=SignInError;break;}
                int flags=fcntl(client,F_GETFL);fcntl(client,F_SETFL,flags|O_NONBLOCK);NSMutableData *request=[NSMutableData data];NSTimeInterval readDeadline=NSDate.timeIntervalSinceReferenceDate+3;
                while([self current:generation]&&request.length<16384&&NSDate.timeIntervalSinceReferenceDate<readDeadline){struct pollfd p={client,POLLIN,0};if(poll(&p,1,100)<=0)continue;unsigned char buffer[2048];ssize_t n=recv(client,buffer,sizeof(buffer),0);if(n<=0)break;[request appendBytes:buffer length:(NSUInteger)n];if([[[NSString alloc] initWithData:request encoding:NSUTF8StringEncoding] containsString:@"\r\n\r\n"])break;}
                NSString *text=[[NSString alloc] initWithData:request encoding:NSUTF8StringEncoding];NSArray *first=[[[text componentsSeparatedByString:@"\r\n"] firstObject] componentsSeparatedByString:@" "];
                BOOL isCallback=first.count==3&&[first[0] isEqual:@"GET"]&&[first[1] hasPrefix:@"/auth/callback?"]&&[first[2] isEqual:@"HTTP/1.1"];
                if(isCallback){NSURL *url=[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@%@",[NSURLComponents componentsWithString:redirect].port,first[1]]];if(NSProcessInfo.processInfo.systemUptime<deadline)callback=[[self class] callback:url state:stateValue clientID:issued redirect:redirect];}
                NSString *response=isCallback?@"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to Clarity to see the sign-in result.":@"HTTP/1.1 404 Not Found\r\nConnection: close\r\nContent-Length: 0\r\n\r\n";
                NSData *responseData=[response dataUsingEncoding:NSUTF8StringEncoding];int noPipe=1;setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&noPipe,sizeof(noPipe));send(client,responseData.bytes,responseData.length,0);close(client);
                if(isCallback){if(!callback)failure=SignInError;break;}
            }
            if(!callback&&!failure)failure=[self current:generation]?@"ChatGPT sign-in timed out. Continue with ChatGPT again.":@"ChatGPT sign-in canceled.";
        }
        if(listener>=0){@synchronized(self){if(self.listener==listener)self.listener=-1;close(listener);}}
        if(![self current:generation])failure=@"ChatGPT sign-in canceled.";
        if(!failure){
            if(!pending){int fd=[self lockState];if(fd<0)failure=StorageError;else{@try{NSMutableDictionary *saved=[self loadState];if(!saved||![self current:generation])failure=SignInError;else{saved[@"pending_registration"]=@{@"client_id":callback[@"client_id"],@"ext_agent_host_id":host};if(![self saveState:saved])failure=StorageError;}}@finally{flock(fd,LOCK_UN);close(fd);}}}
        }
        if(!failure){
            NSInteger status=0;NSDictionary *tokens=[self requestJSON:[NSURL URLWithString:discovery[@"token_endpoint"]] fields:@{@"grant_type":@"authorization_code",@"client_id":callback[@"client_id"],@"code":callback[@"code"],@"code_verifier":verifier,@"redirect_uri":redirect,@"resource":Resource} status:&status];
            if(status!=200||!tokens)failure=NetworkError;
            NSDictionary *identity=failure?nil:[self identity:String(tokens[@"id_token"]) discovery:discovery client:callback[@"client_id"] nonce:nonce];
            NSDictionary *record=identity?[[self class] authorizationRecord:tokens previous:pending identity:identity client:callback[@"client_id"] now:NSDate.date.timeIntervalSince1970]:nil;
            if(!failure&&!record)failure=SignInError;
            if(![self current:generation])failure=@"ChatGPT sign-in canceled.";
            if(!failure){int fd=[self lockState];if(fd<0)failure=StorageError;else{@try{NSMutableDictionary *saved=[self loadState];NSMutableDictionary *records=[saved[@"records"] mutableCopy];NSString *key=record[@"client_id"];NSDictionary *existing=Dictionary(records[key]);if(!saved||(existing&&![existing[@"subject"] isEqual:record[@"subject"]]))failure=SignInError;else if(![self current:generation])failure=@"ChatGPT sign-in canceled.";else{records[key]=record;saved[@"records"]=records;if([saved[@"pending_registration"][@"client_id"] isEqual:key])[saved removeObjectForKey:@"pending_registration"];if(Permitted(record)){saved[@"selection_version"]=NSUUID.UUID.UUIDString;saved[@"active"]=key;}if(![self saveState:saved])failure=StorageError;else if(!Permitted(record))failure=PlanError;}}@finally{flock(fd,LOCK_UN);close(fd);}}}
        }
        dispatch_async(dispatch_get_main_queue(),^{completion(failure);});
    });
}
- (void)withAccessToken:(void (^)(NSString *,NSString *,NSString *))completion {
    dispatch_async(self.queue,^{
        NSString *failure=nil,*token=nil,*client=nil;int fd=[self lockState];
        if(fd<0)failure=StorageError;
        else {@try{
            NSMutableDictionary *state=[self loadState];NSString *active=String(state[@"active"]);NSDictionary *r=Dictionary(state[@"records"][active?:@""]);client=String(r[@"client_id"]);
            NSDictionary *pending=Dictionary(r[@"pending_refresh"]);
            if(!r||(!pending&&!String(r[@"refresh_token"]).length))failure=@"Continue with ChatGPT to connect this account.";
            else if(!Permitted(r))failure=PlanError;
            else if(r[@"earliest_refresh_at"]&&!NumericDate(r[@"earliest_refresh_at"]))failure=SignInError;
            else if(!pending&&[r[@"expires_at"] doubleValue]>NSDate.date.timeIntervalSince1970+60)token=String(r[@"access_token"]);
            else if(!pending&&[r[@"earliest_refresh_at"] doubleValue]>NSDate.date.timeIntervalSince1970){if([r[@"expires_at"] doubleValue]>NSDate.date.timeIntervalSince1970)token=String(r[@"access_token"]);else failure=@"ChatGPT credentials cannot be refreshed yet. Wait briefly and retry.";}
            else {
                // A successful rotating exchange consumes the old renewable credential. Persist its
                // replacement in Keychain before any network-dependent identity validation. Pending
                // credentials are never returned, advertised as connected, or used for inference.
                NSDictionary *discovery=[self discovery];NSInteger status=0;
                NSDictionary *response=pending?Dictionary(pending[@"response"]):(discovery?[self requestJSON:[NSURL URLWithString:discovery[@"token_endpoint"]] fields:@{@"grant_type":@"refresh_token",@"client_id":client,@"refresh_token":r[@"refresh_token"],@"resource":Resource} status:&status]:nil);
                NSTimeInterval received=pending?[pending[@"received_at"] doubleValue]:NSDate.date.timeIntervalSince1970;
                if(pending||status==200){
                    if(!pending){
                        NSMutableDictionary *staged=[r mutableCopy];
                        [staged removeObjectsForKeys:@[@"access_token",@"refresh_token",@"id_token",@"expires_at",@"earliest_refresh_at"]];
                        staged[@"pending_refresh"]=@{@"response":response?:@{},@"received_at":@(received)};
                        NSMutableDictionary *records=[state[@"records"] mutableCopy];records[active]=staged;state[@"records"]=records;
                        if(![self saveState:state])failure=StorageError;
                        r=staged;
                    }
                    NSDictionary *identity=nil,*updated=nil;
                    self.identityServiceUnavailable=NO;
                    if(!failure){
                        if(!discovery)failure=NetworkError;
                        else {
                            if(response[@"id_token"])identity=[self identity:String(response[@"id_token"]) discovery:discovery client:client nonce:nil];
                            if(response[@"id_token"]&&!identity&&self.identityServiceUnavailable)failure=NetworkError;
                            else updated=(!response[@"id_token"]||identity)?[[self class] tokenRecord:response previous:r identity:identity client:client now:received]:nil;
                            if(!failure&&!updated)failure=SignInError;
                        }
                    }
                    if(updated){
                        NSMutableDictionary *verified=[updated mutableCopy];[verified removeObjectForKey:@"pending_refresh"];
                        NSMutableDictionary *records=[state[@"records"] mutableCopy];records[active]=verified;state[@"records"]=records;
                        if(![self saveState:state])failure=StorageError;
                        else if(!Permitted(verified))failure=PlanError;
                        else if([verified[@"expires_at"] doubleValue]<=NSDate.date.timeIntervalSince1970)failure=@"ChatGPT credentials were verified but have expired. Retry to refresh.";
                        else token=String(verified[@"access_token"]);
                    }else if([failure isEqual:SignInError]){
                        // Definitively invalid signature/claims/shape cannot be retried as identity.
                        NSMutableDictionary *clean=[r mutableCopy];[clean removeObjectForKey:@"pending_refresh"];
                        NSMutableDictionary *records=[state[@"records"] mutableCopy];records[active]=clean;state[@"records"]=records;
                        if(![self saveState:state])failure=StorageError;
                    }
                }else{
                    NSString *code=String(response[@"error"]);NSSet *terminal=[NSSet setWithArray:@[@"invalid_grant",@"invalid_refresh_token",@"token_expired",@"refresh_token_expired",@"refresh_token_invalidated",@"refresh_token_reused"]];
                    if([terminal containsObject:code]){NSMutableDictionary *clean=[r mutableCopy];[clean removeObjectsForKeys:@[@"access_token",@"refresh_token",@"id_token"]];NSMutableDictionary *records=[state[@"records"] mutableCopy];records[active]=clean;state[@"records"]=records;failure=[self saveState:state]?@"ChatGPT connection expired or was disconnected. Continue with ChatGPT again.":StorageError;}
                    else failure=[code isEqual:@"invalid_client"]?@"ChatGPT registration is not accepted. Continue with ChatGPT to reconnect.":NetworkError;
                }
            }
        }@finally{flock(fd,LOCK_UN);close(fd);}}
        if(!token&&!failure)failure=SignInError;dispatch_async(dispatch_get_main_queue(),^{completion(failure?nil:token,failure?nil:client,failure);});
    });
}
- (NSString *)activeRegistrationID { @synchronized(self){NSDictionary *s=[self loadState];return String(s[@"active"])?:@"";} }
- (NSDictionary *)selectionSnapshot { @synchronized(self){NSDictionary *s=[self loadState];return @{@"registrationID":String(s[@"active"])?:@"",@"selectionVersion":String(s[@"selection_version"])?:@""};} }
- (BOOL)isSelectionCurrent:(NSDictionary *)snapshot { return [snapshot isEqual:[self selectionSnapshot]]; }
- (BOOL)performIfSelectionCurrent:(NSDictionary *)snapshot action:(void (^)(void))action {
    int fd=[self lockState];if(fd<0)return NO;BOOL current=NO;
    @try{current=[self isSelectionCurrent:snapshot];if(current)action();}@finally{flock(fd,LOCK_UN);close(fd);}return current;
}
- (void)disconnectWithCompletion:(void (^)(NSString *))completion {
    NSString *intended=[self activeRegistrationID];
    [self cancelAuthorization];
    dispatch_async(self.queue,^{
        NSString *failure=nil;int fd=[self lockState];
        if(fd<0)failure=StorageError;
        else {@try{
            NSMutableDictionary *state=[self loadState];NSString *active=intended;NSDictionary *record=Dictionary(state[@"records"][active?:@""]);
            if(!state)failure=StorageError;
            else if(record){
                BOOL confirmed=NO;
                NSDictionary *candidate=Dictionary(record[@"pending_refresh"][@"response"]);
                NSString *renewable=String(candidate[@"refresh_token"])?:String(record[@"refresh_token"]);
                if(renewable.length){NSDictionary *d=[self discovery];NSURL *endpoint=[NSURL URLWithString:String(d[@"revocation_endpoint"])?:@""];if(Endpoint(endpoint)){NSInteger status=0;[self requestJSON:endpoint fields:@{@"token":renewable,@"token_type_hint":@"refresh_token",@"client_id":record[@"client_id"]} status:&status];confirmed=status==200;}}
                else confirmed=YES;
                NSMutableDictionary *clean=[record mutableCopy];[clean removeObjectsForKeys:@[@"access_token",@"refresh_token",@"id_token",@"expires_at",@"earliest_refresh_at",@"pending_refresh"]];NSMutableDictionary *records=[state[@"records"] mutableCopy];records[active]=clean;state[@"records"]=records;
                if(![self saveState:state])failure=StorageError;else if(!confirmed)failure=@"Signed out locally. Remote revocation was not confirmed; disconnect Clarity in ChatGPT Settings to finish.";
            }
        }@finally{flock(fd,LOCK_UN);close(fd);}}
        dispatch_async(dispatch_get_main_queue(),^{completion(failure);});
    });
}

@end
