#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Security/Security.h>
#import <Carbon/Carbon.h>
#import <Vision/Vision.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import "ProviderClient.h"
#import "ContextStore.h"
#import "AudioTranscriber.h"
#import "ChatGPTAuth.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <unistd.h>
#import <libproc.h>

@interface FloatingPanel : NSPanel
@end
@implementation FloatingPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end
@interface DragHandle : NSView
@end
@implementation DragHandle
- (void)mouseDown:(NSEvent *)event { [self.window performWindowDragWithEvent:event]; }
@end
@interface CompactButton : NSButton
@end
@implementation CompactButton
- (void)mouseDown:(NSEvent *)event {
 NSPoint initial=NSEvent.mouseLocation;NSRect frame=self.window.frame;BOOL dragged=NO;
 while(YES){NSEvent *next=[self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged|NSEventMaskLeftMouseUp];if(next.type==NSEventTypeLeftMouseUp)break;NSPoint point=NSEvent.mouseLocation;if(hypot(point.x-initial.x,point.y-initial.y)>3)dragged=YES;if(dragged)[self.window setFrameOrigin:NSMakePoint(frame.origin.x+point.x-initial.x,frame.origin.y+point.y-initial.y)];}
 if(dragged){NSRect r=self.window.frame;NSRect area=(self.window.screen?:NSScreen.mainScreen).visibleFrame;r.origin.x=MAX(NSMinX(area),MIN(r.origin.x,NSMaxX(area)-r.size.width));r.origin.y=MAX(NSMinY(area),MIN(r.origin.y,NSMaxY(area)-r.size.height));[self.window setFrame:r display:YES];}else [NSApp sendAction:self.action to:self.target from:self];
}
@end
@interface App : NSObject <NSApplicationDelegate,WKScriptMessageHandler,WKNavigationDelegate,NSWindowDelegate,NSMenuDelegate>
@property NSPanel *panel;
@property BOOL connectChatGPTOnLaunch;
@property BOOL addChatGPTOnLaunch;
@property BOOL connectingChatGPT;
@property NSView *root;
@property NSString *qaSnapshot;
@property dispatch_source_t snapshotSignal;
@property NSButton *compactButton;
@property NSView *dragHandle;
@property BOOL compact;
@property NSRect expandedFrame;
@property WKWebView *web;
@property NSStatusItem *status;
@property NSMenu *connectionMenu;
@property ProviderClient *client;
@property NSString *contextRoot;
@property NSString *contextCommandID;
@property BOOL importingInterview;
@property AudioTranscriber *audio;
@property NSString *capture;
@property NSString *ocr;
@property BOOL capturing;
@property BOOL diagnosing;
@property BOOL requestActive;
@property(copy) void(^diagnosticCancel)(void);
@property NSDictionary *captureMetadata;
@property int diagnosticSocket;
@property NSDictionary *pendingSubmission;
@property NSUInteger captureGeneration;
@property NSUInteger catalogGeneration;
@property BOOL autoHidden;
@property BOOL captureWasVisible;
@property BOOL captureWasKey;
@property id escapeMonitor;
@property NSTask *captureTask;
@property NSString *capturePath;
@property EventHotKeyRef hotkey;
@property EventHandlerRef hotHandler;
- (void)toggle:(id)sender;
- (void)captureScreen;
@end
// WebKit can request cursor hiding asynchronously, after keyDown has returned.
// Keep this process-local workaround scoped to the focused, expanded chat.
typedef void (*CursorHiddenImplementation)(id, SEL, BOOL);
static CursorHiddenImplementation originalCursorHidden;
static __weak App *cursorVisibilityOwner;
static BOOL ClarityKeepsCursorVisible(void) {
 // Never inspect AppKit windows/views from an off-main cursor request.
 if(!NSThread.isMainThread)return NO;
 App *app=cursorVisibilityOwner;
 if(!app||!NSApp.active||!app.panel||NSApp.keyWindow!=app.panel||!app.panel.visible||app.compact||
    app.capturing||app.autoHidden||app.pendingSubmission||!app.web||app.web.window!=app.panel||
    app.web.hiddenOrHasHiddenAncestor||app.panel.attachedSheet)return NO;
 if(NSApp.modalWindow&&NSApp.modalWindow!=app.panel)return NO;
 NSResponder *responder=app.panel.firstResponder;
 return responder==app.web||([responder isKindOfClass:NSView.class]&&[(NSView*)responder isDescendantOf:app.web]);
}
static void ClaritySetHiddenUntilMouseMoves(id receiver,SEL selector,BOOL hidden) {
 originalCursorHidden(receiver,selector,hidden&&ClarityKeepsCursorVisible()?NO:hidden);
}
static void InstallClarityCursorVisibility(App *owner) {
 NSCAssert(NSThread.isMainThread,@"Install cursor visibility on the main thread");
 cursorVisibilityOwner=owner;
 static dispatch_once_t once;
 dispatch_once(&once,^{
  Method method=class_getClassMethod(NSCursor.class,@selector(setHiddenUntilMouseMoves:));
  if(!method||!method_getImplementation(method)){NSLog(@"Clarity: cursor visibility workaround unavailable");return;}
  originalCursorHidden=(CursorHiddenImplementation)method_getImplementation(method);
  method_setImplementation(method,(IMP)ClaritySetHiddenUntilMouseMoves);
 });
}
static OSStatus hotkeyHandler(EventHandlerCallRef next,EventRef event,void *context) { dispatch_async(dispatch_get_main_queue(), ^{[(__bridge App*)context toggle:nil];}); return noErr; }
static NSString *DiagnosticSocketPath(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Clarity/diagnostics/control.sock"]; }
static BOOL DiagnosticPeer(int fd) {
 uid_t uid;gid_t gid;pid_t pid=0;socklen_t length=sizeof(pid);
 if(getpeereid(fd,&uid,&gid)||uid!=getuid()||getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&length)||pid<=0)return NO;
 char path[PROC_PIDPATHINFO_MAXSIZE]={0};if(proc_pidpath(pid,path,sizeof(path))<=0)return NO;
 if(![[@(path) stringByResolvingSymlinksInPath]isEqual:[NSBundle.mainBundle.executablePath stringByResolvingSymlinksInPath]])return NO;
 SecCodeRef peer=NULL;SecRequirementRef requirement=NULL;BOOL valid=NO;
 SecCodeRef own=NULL;
 if(SecCodeCopySelf(kSecCSDefaultFlags,&own)==errSecSuccess&&SecCodeCopyDesignatedRequirement(own,kSecCSDefaultFlags,&requirement)==errSecSuccess&&SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)@{(__bridge id)kSecGuestAttributePid:@(pid)},kSecCSDefaultFlags,&peer)==errSecSuccess)valid=SecCodeCheckValidity(peer,kSecCSDefaultFlags,requirement)==errSecSuccess;
 if(own)CFRelease(own);
 if(peer)CFRelease(peer);if(requirement)CFRelease(requirement);return valid;
}

static BOOL ChatGPTModelSupportsMode(NSDictionary *model, NSString *mode) {
 NSArray *modalities=model[@"input_modalities"],*efforts=model[@"supported_reasoning_efforts"];
 return (!modalities||[modalities containsObject:@"image"])&&(!efforts||[efforts containsObject:[mode isEqual:@"think"]?@"high":@"low"]);
}
static NSDictionary *ReconciledChatGPTModels(NSArray *models, NSDictionary *settings) {
 NSMutableDictionary *choices=[NSMutableDictionary dictionary];
 for(NSString *mode in @[@"fast",@"think"]){NSString *key=[mode isEqual:@"fast"]?@"chatgptFastModel":@"chatgptThinkModel";NSString *chosen=nil;
  for(NSDictionary *model in models)if(ChatGPTModelSupportsMode(model,mode)&&[model[@"slug"] isEqual:settings[key]]){chosen=model[@"slug"];break;}
  if(!chosen)for(NSDictionary *model in models)if(ChatGPTModelSupportsMode(model,mode)){chosen=model[@"slug"];break;}
  if(chosen)choices[key]=chosen;
 }
 return choices.copy;
}
@implementation App
- (void)startDiagnosticListener {
 NSString *path=DiagnosticSocketPath(),*directory=path.stringByDeletingLastPathComponent;
 [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
 struct stat info;if(lstat(directory.fileSystemRepresentation,&info)||info.st_uid!=getuid()||!S_ISDIR(info.st_mode)||(info.st_mode&0077))return;
 int fd=socket(AF_UNIX,SOCK_STREAM,0);if(fd<0)return;struct sockaddr_un address={0};address.sun_family=AF_UNIX;if(strlen(path.fileSystemRepresentation)>=sizeof(address.sun_path)){close(fd);return;}strlcpy(address.sun_path,path.fileSystemRepresentation,sizeof(address.sun_path));
 // Only one GUI app may own this control endpoint. Never unlink an active listener.
 int probe=socket(AF_UNIX,SOCK_STREAM,0);BOOL active=connect(probe,(struct sockaddr*)&address,sizeof(address))==0;close(probe);if(active){close(fd);return;}
 unlink(address.sun_path);if(bind(fd,(struct sockaddr*)&address,sizeof(address))||chmod(address.sun_path,0600)||listen(fd,2)){close(fd);return;}self.diagnosticSocket=fd;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{while(YES){int peer=accept(fd,NULL,NULL);if(peer<0)break;struct timeval timeout={16,0};setsockopt(peer,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));setsockopt(peer,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));int noSig=1;setsockopt(peer,SOL_SOCKET,SO_NOSIGPIPE,&noSig,sizeof(noSig));char request[64]={0};ssize_t count=read(peer,request,sizeof(request)-1);if(count!=22||memcmp(request,"diagnose-screen-access",22)||!DiagnosticPeer(peer)){close(peer);continue;}
 dispatch_semaphore_t finished=dispatch_semaphore_create(0);__block NSData *response=nil;
 dispatch_async(dispatch_get_main_queue(),^{[self diagnoseScreenAccess:^(NSDictionary *metadata){response=[NSJSONSerialization dataWithJSONObject:metadata options:0 error:nil];dispatch_semaphore_signal(finished);}];});
 if(dispatch_semaphore_wait(finished,dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC))==0&&response){const char *bytes=response.bytes;NSUInteger remaining=response.length;while(remaining){ssize_t sent=write(peer,bytes,remaining);if(sent<=0)break;bytes+=sent;remaining-=sent;}}close(peer);
 }});
}
- (NSDictionary*)settings {
 NSUserDefaults *d=NSUserDefaults.standardUserDefaults;[d synchronize];
 NSString *registration=[ChatGPTAuth.shared activeRegistrationID]?:@"";
 NSDictionary *catalogs=[d dictionaryForKey:@"chatgptCatalogs"]?:@{};
 NSArray *models=catalogs[registration]?:@[];BOOL connected=[ChatGPTAuth.shared canResolveAccessToken];
 NSDictionary *selected=@{@"chatgptFastModel":[d stringForKey:@"chatgptFastModel"]?:@"gpt-6.1-sol",@"chatgptThinkModel":[d stringForKey:@"chatgptThinkModel"]?:@"gpt-6.1-sol"};
 NSDictionary *compatible=ReconciledChatGPTModels(models,selected);
 BOOL configured=[compatible[@"chatgptFastModel"] isEqual:selected[@"chatgptFastModel"]]&&[compatible[@"chatgptThinkModel"] isEqual:selected[@"chatgptThinkModel"]];
 NSString *connectionState=self.connectingChatGPT?@"connecting":!connected?@"disconnected":!configured?@"needs-models":@"ready";
 return @{@"provider":[d stringForKey:@"provider"]?:@"openai",@"endpoint":[d stringForKey:@"endpoint"]?:@"https://api.openai.com/v1/responses",@"fastModel":[d stringForKey:@"fastModel"]?:@"gpt-5.4-mini",@"thinkModel":[d stringForKey:@"thinkModel"]?:@"gpt-5.4-mini",@"ollamaThink":@([d boolForKey:@"ollamaThink"]),@"keyConfigured":@([self key].length>0),@"chatgptFastModel":[d stringForKey:@"chatgptFastModel"]?:@"gpt-6.1-sol",@"chatgptThinkModel":[d stringForKey:@"chatgptThinkModel"]?:@"gpt-6.1-sol",@"chatgptRegistration":registration,@"chatgptModels":models,@"chatgptConnected":connected?@YES:@NO,@"chatgptState":connectionState,@"chatgptModelCount":@(models.count)};
}
- (void)stopForAccountChange { [self cancelPendingCapture];[self.client cancel];self.requestActive=NO;[self.client resetContext]; }
- (void)connectChatGPT:(id)sender { [self startChatGPTAdding:NO]; }
- (void)addChatGPT:(id)sender { [self startChatGPTAdding:YES]; }
- (void)startChatGPTAdding:(BOOL)adding { [self startChatGPTAdding:adding registration:nil]; }
- (void)startChatGPTAdding:(BOOL)adding registration:(NSString*)registration {
 if(self.connectingChatGPT)return;[self stopForAccountChange];self.connectingChatGPT=YES;[self emit:@"settings" data:[self settings]];
 void(^open)(NSURL*)=^(NSURL *url){[NSWorkspace.sharedWorkspace openURL:url];};
 void(^finished)(NSString*)=^(NSString *error){self.connectingChatGPT=NO;[self emit:@"settings" data:[self settings]];if(error){[self emit:@"status" data:@{@"message":error,@"error":@YES}];return;}
 [self stopForAccountChange];[self refreshChatGPTModels:nil];NSString *welcomeKey=[@"chatgptWelcome-" stringByAppendingString:[ChatGPTAuth.shared activeRegistrationID]?:@""];if([NSUserDefaults.standardUserDefaults boolForKey:welcomeKey])return;[NSUserDefaults.standardUserDefaults setBool:YES forKey:welcomeKey];NSAlert *alert=[NSAlert new];alert.messageText=@"ChatGPT is connected";alert.informativeText=@"Clarity can use your ChatGPT plan after a successful provider check. Your plan and app usage limits apply. Choose Use ChatGPT plan in ChatGPT connection when ready. Manage access and limits in ChatGPT Settings → Usage.";[alert addButtonWithTitle:@"Continue"];[alert runModal];};
 if(registration)[ChatGPTAuth.shared beginAuthorizationForAccountIdentifier:registration openingBrowser:open completion:finished];else if(adding)[ChatGPTAuth.shared beginAuthorizationForNewAccountOpeningBrowser:open completion:finished];else[ChatGPTAuth.shared beginAuthorizationOpeningBrowser:open completion:finished];
}
- (void)cancelChatGPTConnection:(id)sender { [ChatGPTAuth.shared cancelAuthorization];self.connectingChatGPT=NO;[self emit:@"settings" data:[self settings]]; }
- (void)refreshChatGPTModels:(id)sender {
 NSDictionary *expected=[ChatGPTAuth.shared selectionSnapshot];NSUInteger generation=++self.catalogGeneration;
 [ProviderClient chatGPTModelsForSelection:expected completion:^(NSDictionary *catalog,NSString *error){
 if(generation!=self.catalogGeneration||![ChatGPTAuth.shared isSelectionCurrent:expected])return;
 if(error){[self emit:@"settings" data:[self settings]];[self emit:@"status" data:@{@"message":error,@"error":@YES}];return;}
 if(![catalog[@"selection"] isEqual:expected])return;
 BOOL saved=[ChatGPTAuth.shared performIfSelectionCurrent:expected action:^{
 NSUserDefaults *d=NSUserDefaults.standardUserDefaults;[d synchronize];NSMutableDictionary *catalogs=[[d dictionaryForKey:@"chatgptCatalogs"]?:@{} mutableCopy];catalogs[catalog[@"registrationID"]]=catalog[@"models"];[d setObject:catalogs forKey:@"chatgptCatalogs"];
 NSDictionary *choices=ReconciledChatGPTModels(catalog[@"models"],@{@"chatgptFastModel":[d stringForKey:@"chatgptFastModel"]?:@"gpt-6.1-sol",@"chatgptThinkModel":[d stringForKey:@"chatgptThinkModel"]?:@"gpt-6.1-sol"});
 for(NSString *key in @[@"chatgptFastModel",@"chatgptThinkModel"]){if(choices[key])[d setObject:choices[key] forKey:key];else[d removeObjectForKey:key];}[d synchronize];
 }];
 if(!saved)return;
 [self emit:@"settings" data:[self settings]];
 [self emit:@"status" data:@{@"message":[[self settings][@"chatgptState"] isEqual:@"needs-models"]?@"ChatGPT models refreshed, but this catalog has no compatible selection for one or both modes. Open ChatGPT connection to review models.":@"ChatGPT models refreshed. Compatible Fast and Think choices are ready in ChatGPT connection."}];
 }];
}
- (void)useChatGPT:(id)sender { [self stopForAccountChange];[NSUserDefaults.standardUserDefaults setObject:@"chatgpt" forKey:@"provider"];[NSUserDefaults.standardUserDefaults synchronize];[self emit:@"settings" data:[self settings]]; }
- (void)selectChatGPTModel:(NSMenuItem*)sender { [self stopForAccountChange];NSDictionary *selection=sender.representedObject;[NSUserDefaults.standardUserDefaults setObject:selection[@"slug"] forKey:selection[@"key"]];[NSUserDefaults.standardUserDefaults synchronize];[self emit:@"settings" data:[self settings]]; }
- (void)selectChatGPTAccount:(NSMenuItem*)sender { if(self.connectingChatGPT){[self emit:@"status" data:@{@"message":@"Finish or cancel the ChatGPT connection before switching accounts.",@"error":@YES}];return;}[self stopForAccountChange];NSString *identifier=sender.representedObject;for(NSDictionary *account in [ChatGPTAuth.shared accounts])if([account[@"id"] isEqual:identifier]&&(![account[@"connected"] boolValue]||![account[@"planEnabled"] boolValue])){[self startChatGPTAdding:NO registration:identifier];return;}dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{NSError *error=nil;BOOL selected=[ChatGPTAuth.shared selectAccount:identifier error:&error];dispatch_async(dispatch_get_main_queue(),^{if(!selected){[self emit:@"status" data:@{@"message":@"Could not select that ChatGPT account. Reconnect it.",@"error":@YES}];return;}[self stopForAccountChange];[self refreshChatGPTModels:nil];});}); }
- (void)disconnectChatGPT:(id)sender { [self stopForAccountChange];[ChatGPTAuth.shared disconnectWithCompletion:^(NSString *error){[self emit:@"settings" data:[self settings]];[self emit:@"status" data:@{@"message":error?:@"Clarity disconnected from ChatGPT. Other apps and Codex remain signed in.",@"error":@(error!=nil)}];}]; }
- (void)manageChatGPTUsage:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://chatgpt.com/settings/usage"]]; }
- (void)externalSelectAccount:(NSNotification*)note { NSString *identifier=note.userInfo[@"id"];if(![identifier isKindOfClass:NSString.class]||identifier.length>256)return;dispatch_async(dispatch_get_main_queue(),^{NSMenuItem *item=[NSMenuItem new];item.representedObject=identifier;[self selectChatGPTAccount:item];}); }
- (void)externalAccountChanged:(NSNotification*)note { dispatch_async(dispatch_get_main_queue(),^{[self stopForAccountChange];[self refreshChatGPTModels:nil];}); }
- (void)externalChatGPTConnect:(NSNotification*)note { dispatch_async(dispatch_get_main_queue(),^{[self startChatGPTAdding:[note.userInfo[@"add"] boolValue]];}); }
- (NSDictionary *)connectionSnapshot {return @{@"connected":[ChatGPTAuth.shared canResolveAccessToken]?@YES:@NO,@"accounts":[ChatGPTAuth.shared accounts],@"label":[ChatGPTAuth.shared accountLabel]?:@"Not connected"};}
- (void)showConnectionMenu:(id)sender {
 if(self.requestActive||self.pendingSubmission||self.capturing||self.diagnosing||self.importingInterview)return;
 NSMenu *menu=[NSMenu new];[self populateConnectionMenu:menu];
 [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(16,128) inView:self.root];
}
- (void)menuWillOpen:(NSMenu*)menu {if(menu==self.connectionMenu||menu==self.status.menu)[self populateConnectionMenu:menu];}
- (void)populateConnectionMenu:(NSMenu*)menu {
 menu.autoenablesItems=NO;
 while(menu.numberOfItems>0)[menu removeItemAtIndex:0];
 [menu addItemWithTitle:@"Expand / Collapse Clarity  ⌃⌥Space" action:@selector(toggle:) keyEquivalent:@""];[menu addItemWithTitle:@"New screenshot" action:@selector(captureScreen) keyEquivalent:@""];[menu addItem:NSMenuItem.separatorItem];
 NSDictionary *connection=[self connectionSnapshot];BOOL connected=[connection[@"connected"] boolValue];NSString *label=connected?connection[@"label"]:@"Not connected";NSMenuItem *account=[menu addItemWithTitle:[@"ChatGPT: " stringByAppendingString:label] action:nil keyEquivalent:@""];account.enabled=NO;
 [menu addItemWithTitle:@"Continue with ChatGPT" action:@selector(connectChatGPT:) keyEquivalent:@""];[menu addItemWithTitle:@"Add another ChatGPT account" action:@selector(addChatGPT:) keyEquivalent:@""];[menu addItemWithTitle:@"Cancel ChatGPT connection" action:@selector(cancelChatGPTConnection:) keyEquivalent:@""];
 for(NSDictionary *saved in connection[@"accounts"]){NSMenuItem *item=[menu addItemWithTitle:saved[@"label"] action:@selector(selectChatGPTAccount:) keyEquivalent:@""];item.representedObject=saved[@"id"];item.state=[saved[@"active"] boolValue]?NSControlStateValueOn:NSControlStateValueOff;item.enabled=!self.connectingChatGPT;}
 [menu addItemWithTitle:@"Refresh ChatGPT models" action:@selector(refreshChatGPTModels:) keyEquivalent:@""];[menu addItemWithTitle:@"Use ChatGPT plan" action:@selector(useChatGPT:) keyEquivalent:@""];
 NSDictionary *settings=[self settings];
 for(NSString *mode in @[@"Fast",@"Think"]){NSString *key=[mode isEqual:@"Fast"]?@"chatgptFastModel":@"chatgptThinkModel";NSMenuItem *parent=[menu addItemWithTitle:[mode stringByAppendingString:@" ChatGPT model"] action:nil keyEquivalent:@""];NSMenu *choices=[NSMenu new];parent.submenu=choices;
 for(NSDictionary *model in settings[@"chatgptModels"]){if(!ChatGPTModelSupportsMode(model,[mode isEqual:@"Fast"]?@"fast":@"think"))continue;NSMenuItem *item=[choices addItemWithTitle:model[@"display_name"] action:@selector(selectChatGPTModel:) keyEquivalent:@""];item.target=self;item.representedObject=@{@"key":key,@"slug":model[@"slug"]};item.state=[settings[key] isEqual:model[@"slug"]]?NSControlStateValueOn:NSControlStateValueOff;}parent.enabled=connected&&!self.connectingChatGPT&&choices.numberOfItems>0;}
 [menu addItemWithTitle:@"Manage ChatGPT usage" action:@selector(manageChatGPTUsage:) keyEquivalent:@""];[menu addItemWithTitle:@"Disconnect Clarity from ChatGPT" action:@selector(disconnectChatGPT:) keyEquivalent:@""];[menu addItem:NSMenuItem.separatorItem];[menu addItemWithTitle:@"Quit Clarity" action:@selector(quit:) keyEquivalent:@"q"];for(NSMenuItem *item in menu.itemArray){item.target=self;if(item.action==@selector(connectChatGPT:)||item.action==@selector(addChatGPT:))item.enabled=!self.connectingChatGPT;else if(item.action==@selector(cancelChatGPTConnection:))item.enabled=self.connectingChatGPT;else if(item.action==@selector(refreshChatGPTModels:)||item.action==@selector(useChatGPT:)||item.action==@selector(disconnectChatGPT:))item.enabled=connected&&!self.connectingChatGPT;}
}

- (NSMutableDictionary*)keyQuery { return [@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,(__bridge id)kSecAttrService:@"local.clarity.overlay",(__bridge id)kSecAttrAccount:@"openai"} mutableCopy]; }
- (NSString*)key { NSMutableDictionary *q=[self keyQuery];q[(__bridge id)kSecReturnData]=@YES; CFTypeRef data=NULL;OSStatus s=SecItemCopyMatching((__bridge CFDictionaryRef)q,&data);if(s!=errSecSuccess)return @"";return [[NSString alloc]initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding]?:@""; }
- (void)emit:(NSString*)type data:(NSDictionary*)data { if(!self.web)return;if([type isEqual:@"settings"]){NSMutableDictionary *publicSettings=[data mutableCopy];[publicSettings removeObjectForKey:@"chatgptRegistration"];[publicSettings removeObjectForKey:@"chatgptModels"];data=publicSettings;}[self.web callAsyncJavaScript:@"window.nativeEvent(type, payload)" arguments:@{@"type":type,@"payload":data?:@{}} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil]; }
- (void)applicationDidFinishLaunching:(NSNotification*)n {
 InstallClarityCursorVisibility(self);[self startDiagnosticListener];[NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(systemWillSleep:) name:NSWorkspaceWillSleepNotification object:nil];
 [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];self.client=[ProviderClient new];[self.client setContextOverride:[NSUserDefaults.standardUserDefaults stringForKey:@"workspaceMode"]?:@"coding"];
 __weak App *escapeSelf=self;self.escapeMonitor=[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent *event){if(event.keyCode==53&&escapeSelf.diagnosticCancel){escapeSelf.diagnosticCancel();return nil;}if(event.keyCode==53&&escapeSelf.pendingSubmission){[escapeSelf cancelPendingCapture];return nil;}return event;}];
 if(self.qaSnapshot){signal(SIGUSR1,SIG_IGN);self.snapshotSignal=dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,SIGUSR1,0,dispatch_get_main_queue());__weak App *weak=self;dispatch_source_set_event_handler(self.snapshotSignal,^{App *app=weak;if(!app)return;[app.web takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image,NSError *error){if(!image){NSLog(@"QA snapshot failed: %@",error);return;}NSBitmapImageRep *rep=[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];[[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]writeToFile:app.qaSnapshot atomically:YES];NSDictionary *metadata=@{@"os":NSProcessInfo.processInfo.operatingSystemVersionString,@"appScreenCapturePermission":@(CGPreflightScreenCaptureAccess()),@"frame":NSStringFromRect(app.panel.frame),@"compact":@(app.compact),@"sharingType":@(app.panel.sharingType),@"glassClassAvailable":@(NSClassFromString(@"NSGlassEffectView")!=Nil)};[[NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted error:nil]writeToFile:[app.qaSnapshot stringByAppendingString:@".json"] atomically:YES];}];});dispatch_resume(self.snapshotSignal);}

 NSMenu *main=[NSMenu new];NSMenuItem *application=[NSMenuItem new];application.title=@"Clarity";self.connectionMenu=[[NSMenu alloc]initWithTitle:@"Clarity"];self.connectionMenu.delegate=self;application.submenu=self.connectionMenu;[main addItem:application];NSMenuItem*edit=[NSMenuItem new];edit.title=@"Edit";NSMenu*editMenu=[[NSMenu alloc]initWithTitle:@"Edit"];NSArray*titles=@[@"Undo",@"Redo",@"Cut",@"Copy",@"Paste",@"Select All"];NSArray*selectors=@[@"undo:",@"redo:",@"cut:",@"copy:",@"paste:",@"selectAll:"];NSArray*keys=@[@"z",@"Z",@"x",@"c",@"v",@"a"];for(NSUInteger i=0;i<titles.count;i++){NSMenuItem*item=[[NSMenuItem alloc]initWithTitle:titles[i] action:NSSelectorFromString(selectors[i]) keyEquivalent:keys[i]];[editMenu addItem:item];}edit.submenu=editMenu;[main addItem:edit];NSApp.mainMenu=main;
 WKWebViewConfiguration *c=[WKWebViewConfiguration new];[c.userContentController addScriptMessageHandler:self name:@"native"];
 self.web=[[WKWebView alloc]initWithFrame:NSZeroRect configuration:c];self.web.navigationDelegate=self;self.web.inspectable=NO;self.web.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
 self.panel=[[FloatingPanel alloc]initWithContentRect:NSMakeRect(170,150,460,560) styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];self.panel.title=@"Clarity";self.panel.minSize=NSMakeSize(360,480);self.panel.level=NSFloatingWindowLevel;self.panel.sharingType=NSWindowSharingNone;self.panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;self.panel.hidesOnDeactivate=NO;self.panel.delegate=self;self.panel.releasedWhenClosed=NO;self.panel.opaque=NO;self.panel.backgroundColor=[NSColor colorWithSRGBRed:0.071 green:0.078 blue:0.075 alpha:1];self.panel.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];self.panel.hasShadow=YES;
 self.root=[[NSView alloc]initWithFrame:NSMakeRect(0,0,460,560)];self.root.wantsLayer=YES;self.root.layer.cornerRadius=20;self.root.layer.masksToBounds=YES;self.panel.contentView=self.root;
 // One opaque surface gives text the same contrast in every system appearance.
 self.root.layer.backgroundColor=[NSColor colorWithSRGBRed:0.071 green:0.078 blue:0.075 alpha:1].CGColor;
 self.web.frame=self.root.bounds;self.web.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;self.web.underPageBackgroundColor=[NSColor colorWithSRGBRed:0.071 green:0.078 blue:0.075 alpha:1];[self.root addSubview:self.web];
 self.dragHandle=[[DragHandle alloc]initWithFrame:NSMakeRect(0,self.root.bounds.size.height-34,self.root.bounds.size.width-52,34)];self.dragHandle.autoresizingMask=NSViewWidthSizable|NSViewMinYMargin;[self.dragHandle setAccessibilityLabel:@"Drag Clarity window"];[self.root addSubview:self.dragHandle];
 self.compactButton=[[CompactButton alloc]initWithFrame:NSMakeRect(0,0,52,52)];self.compactButton.bordered=NO;self.compactButton.title=@"◈";self.compactButton.font=[NSFont systemFontOfSize:26 weight:NSFontWeightMedium];self.compactButton.target=self;self.compactButton.action=@selector(expand:);self.compactButton.toolTip=@"Open Clarity · drag to move";[self.compactButton setAccessibilityLabel:@"Open Clarity"];self.compactButton.hidden=YES;[self.root addSubview:self.compactButton];
 NSString *saved=[NSUserDefaults.standardUserDefaults stringForKey:@"expandedFrame"];if(saved.length){NSRect rect=NSRectFromString(saved);if(rect.size.width>=360&&rect.size.height>=280)[self.panel setFrame:rect display:NO];}[self clampPanel];
 // The floating button and global shortcut provide access without a menu-bar item.
 [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(externalChatGPTConnect:) name:@"local.clarity.connectChatGPT" object:nil];
 [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(externalAccountChanged:) name:@"local.clarity.accountChanged" object:nil];
 [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(externalSelectAccount:) name:@"local.clarity.selectAccount" object:nil];
 if(self.connectChatGPTOnLaunch)dispatch_async(dispatch_get_main_queue(),^{[self startChatGPTAdding:self.addChatGPTOnLaunch];});
 EventTypeSpec spec={kEventClassKeyboard,kEventHotKeyPressed};InstallApplicationEventHandler(hotkeyHandler,1,&spec,(__bridge void*)self,&_hotHandler);EventHotKeyID ident={'CLAR',1};OSStatus status=RegisterEventHotKey(kVK_Space,controlKey|optionKey,ident,GetApplicationEventTarget(),0,&_hotkey);if(status!=noErr)NSLog(@"Clarity: global shortcut unavailable; use the floating button.");
 NSURL *url=[NSBundle.mainBundle URLForResource:@"index" withExtension:@"html"];[self.web loadFileURL:url allowingReadAccessToURL:url.URLByDeletingLastPathComponent];[self show];
}
- (void)clampPanel { NSRect frame=self.panel.frame;NSScreen *screen=self.panel.screen?:NSScreen.mainScreen;for(NSScreen *candidate in NSScreen.screens)if(NSIntersectsRect(frame,candidate.visibleFrame)){screen=candidate;break;}NSRect area=screen.visibleFrame;frame.size.width=MIN(MAX(frame.size.width,self.panel.minSize.width),area.size.width);frame.size.height=MIN(MAX(frame.size.height,self.panel.minSize.height),area.size.height);frame.origin.x=MAX(NSMinX(area),MIN(frame.origin.x,NSMaxX(area)-frame.size.width));frame.origin.y=MAX(NSMinY(area),MIN(frame.origin.y,NSMaxY(area)-frame.size.height));[self.panel setFrame:frame display:YES]; }
- (void)show { [self.panel makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES]; }
- (void)collapse:(id)sender { if(self.compact)return;self.expandedFrame=self.panel.frame;[NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(self.expandedFrame) forKey:@"expandedFrame"];self.compact=YES;self.dragHandle.hidden=YES;self.web.hidden=YES;self.compactButton.hidden=NO;self.panel.minSize=NSMakeSize(52,52);self.panel.maxSize=NSMakeSize(52,52);NSRect r=self.expandedFrame;r.origin.y=NSMaxY(r)-52;r.size=NSMakeSize(52,52);[self.panel setFrame:r display:YES];[self clampPanel]; }
- (void)expand:(id)sender { if(self.compact){NSRect compact=self.panel.frame;NSRect r=self.expandedFrame;r.origin.x=compact.origin.x;r.origin.y=NSMaxY(compact)-r.size.height;self.compact=NO;self.panel.maxSize=NSMakeSize(CGFLOAT_MAX,CGFLOAT_MAX);self.panel.minSize=NSMakeSize(360,480);[self.panel setFrame:r display:YES];self.web.hidden=NO;self.dragHandle.hidden=NO;self.compactButton.hidden=YES;[self clampPanel];}[self show];[self emit:@"focus" data:nil]; }
- (void)toggle:(id)sender { if(self.pendingSubmission||self.diagnosing||self.capturing)return;if(self.compact||!self.panel.visible)[self expand:nil];else[self collapse:nil]; }
- (BOOL)windowShouldClose:(NSWindow*)sender { [self collapse:nil];return NO; }
- (void)windowDidResize:(NSNotification*)notification { if(!self.compact)[NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(self.panel.frame) forKey:@"expandedFrame"]; }
- (void)windowDidMove:(NSNotification*)notification { if(!self.compact)[NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(self.panel.frame) forKey:@"expandedFrame"]; }
- (AudioTranscriber *)audioTranscriber {if(!self.audio){__weak App *weak=self;self.audio=[[AudioTranscriber alloc]initWithEvent:^(NSString *type,NSDictionary *payload){if(![type isEqual:@"audioTranscript"])[weak emit:type data:payload];}];}return self.audio;}
- (NSString *)recentMeetingContext {return [[self.audio recentTranscriptForSeconds:30 limit:6000] copy]?:@"";}
- (void)systemWillSleep:(NSNotification *)notification {[self.audio stop];}
- (void)quit:(id)sender { [self.audio shutdown]; [ChatGPTAuth.shared cancelAuthorization]; [self cancelPendingCapture];[self.client cancel];self.requestActive=NO;if(self.captureTask.running)[self.captureTask terminate];if(self.capturePath)[NSFileManager.defaultManager removeItemAtPath:self.capturePath error:nil];[NSApp terminate:nil]; }
- (void)applicationWillTerminate:(NSNotification*)n { [self.audio shutdown];[NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self]; [ChatGPTAuth.shared cancelAuthorization];[NSDistributedNotificationCenter.defaultCenter removeObserver:self]; if(self.escapeMonitor)[NSEvent removeMonitor:self.escapeMonitor]; if(self.hotkey)UnregisterEventHotKey(self.hotkey);if(self.hotHandler)RemoveEventHandler(self.hotHandler); }
- (void)webView:(WKWebView*)wv decidePolicyForNavigationAction:(WKNavigationAction*)action decisionHandler:(void(^)(WKNavigationActionPolicy))handler { NSURL*url=action.request.URL;NSURL*trusted=[NSBundle.mainBundle URLForResource:@"index" withExtension:@"html"];handler(action.targetFrame.mainFrame && url.isFileURL && [url.URLByStandardizingPath isEqual:trusted.URLByStandardizingPath]?WKNavigationActionPolicyAllow:WKNavigationActionPolicyCancel); }
- (void)userContentController:(WKUserContentController*)uc didReceiveScriptMessage:(WKScriptMessage*)m {
 NSURL *trusted=[NSBundle.mainBundle URLForResource:@"index" withExtension:@"html"];if(!m.frameInfo.mainFrame||!m.frameInfo.request.URL.isFileURL||![m.frameInfo.request.URL.URLByStandardizingPath isEqual:trusted.URLByStandardizingPath]||![m.body isKindOfClass:NSDictionary.class])return;
 NSDictionary*b=m.body;NSString*a=b[@"action"];if(![a isKindOfClass:NSString.class])return;
 if([a isEqual:@"ready"]||[a isEqual:@"settings"]){[self emit:@"settings" data:[self settings]];[self emit:@"workspace" data:[self.client contextStatus]];[self emit:@"audioStatus" data:[[self audioTranscriber] status]];return;}
 if([a isEqual:@"audioStatus"]){[self emit:@"audioStatus" data:[[self audioTranscriber] status]];return;}
 if([a isEqual:@"audioStart"]){[[self audioTranscriber] startWithSource:@"both" locale:@"en-US"];return;}
 if([a isEqual:@"audioStop"]){[self.audio stop];return;}
 if([a isEqual:@"connectionMenu"]){[self showConnectionMenu:nil];return;}
 if([a isEqual:@"importInterview"]){[self importInterview];return;}
 if([a isEqual:@"hide"]||[a isEqual:@"collapse"]){if(!self.pendingSubmission)[self collapse:nil];return;}
 if([a isEqual:@"drag"]){return;}if([a isEqual:@"quit"]){[self quit:nil];return;}
 if([a isEqual:@"cancel"]){if(self.pendingSubmission||self.diagnosticCancel)[self cancelPendingCapture];else [self.client cancel];self.requestActive=NO;return;}
 if([a isEqual:@"newSession"]){[self newSession];return;}
 if([a isEqual:@"context"]){NSString *identifier=b[@"id"];if(![identifier isKindOfClass:NSString.class]||!identifier.length||identifier.length>100)return;self.contextCommandID=identifier;[self handleContextCommand:b[@"text"]];self.contextCommandID=nil;return;}
 if([a isEqual:@"copy"]){NSString*t=b[@"text"];if([t isKindOfClass:NSString.class]&&t.length<=400000){[NSPasteboard.generalPasteboard clearContents];[NSPasteboard.generalPasteboard setString:t forType:NSPasteboardTypeString];}return;}
 if([a isEqual:@"capture"]){[self captureScreen];return;}if([a isEqual:@"removeCapture"]){self.capture=nil;self.ocr=nil;[self emit:@"captureRemoved" data:nil];return;}

 if([a isEqual:@"submit"])[self submitRequest:b];

}
- (void)restoreAutomaticCapture {
 if(!self.autoHidden)return;self.autoHidden=NO;if(self.captureWasVisible){[self.panel orderFront:nil];if(self.captureWasKey&&NSApp.active)[self.panel makeKeyWindow];}
}
- (void)cancelPendingCapture {
 if(self.diagnosticCancel){self.diagnosticCancel();return;}
 if(self.capturing){++self.captureGeneration;self.capturing=NO;if(self.captureTask.running)[self.captureTask terminate];self.captureTask=nil;if(self.capturePath)[NSFileManager.defaultManager removeItemAtPath:self.capturePath error:nil];self.capturePath=nil;[self.panel orderFront:nil];}
 if(!self.pendingSubmission)return;NSString *rid=self.pendingSubmission[@"requestId"];self.pendingSubmission=nil;++self.captureGeneration;[self restoreAutomaticCapture];[self emit:@"canceled" data:@{@"id":rid,@"text":@""}];
}
- (NSDictionary*)prepareImage:(NSImage*)image {
 NSBitmapImageRep *rep=[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];if(!rep||rep.pixelsWide<1||rep.pixelsHigh<1)return nil;
 CGFloat scale=MIN(1.0,1920.0/MAX(rep.pixelsWide,rep.pixelsHigh));NSSize size=NSMakeSize(rep.pixelsWide*scale,rep.pixelsHigh*scale);NSImage*resized=[[NSImage alloc]initWithSize:size];[resized lockFocus];[image drawInRect:NSMakeRect(0,0,size.width,size.height)];[resized unlockFocus];NSBitmapImageRep*out=[NSBitmapImageRep imageRepWithData:resized.TIFFRepresentation];NSData*jpeg=[out representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@0.8}];if(!jpeg||jpeg.length>5000000)return nil;
 NSString *ocr=@"";VNRecognizeTextRequest *request=[VNRecognizeTextRequest new];request.recognitionLevel=VNRequestTextRecognitionLevelAccurate;VNImageRequestHandler *handler=[[VNImageRequestHandler alloc]initWithData:jpeg options:@{}];if([handler performRequests:@[request] error:nil]){NSMutableArray *lines=[NSMutableArray new];for(VNRecognizedTextObservation *observation in request.results){NSString *text=[observation topCandidates:1].firstObject.string;if(text)[lines addObject:text];}ocr=[lines componentsJoinedByString:@"\n"];}
 return @{@"dataURL":[@"data:image/jpeg;base64," stringByAppendingString:[jpeg base64EncodedStringWithOptions:0]],@"ocr":ocr};
}
// Legacy preflight is metadata only. ScreenCaptureKit is the acquisition authority.
- (BOOL)legacyCapturePreflight { return CGPreflightScreenCaptureAccess(); }
- (BOOL)captureCurrent:(NSUInteger)generation { return generation==self.captureGeneration&&(self.pendingSubmission||self.diagnosing); }
- (void)shareableContent:(void(^)(SCShareableContent*,NSError*))completion { [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:completion]; }
- (void)screenshotDisplay:(SCDisplay*)display completion:(void(^)(NSImage*,NSError*))completion {
 SCContentFilter *filter=[[SCContentFilter alloc]initWithDisplay:display excludingWindows:@[]];SCStreamConfiguration *config=[SCStreamConfiguration new];config.width=display.width;config.height=display.height;config.showsCursor=NO;config.capturesAudio=NO;
 [SCScreenshotManager captureImageWithFilter:filter configuration:config completionHandler:^(CGImageRef image,NSError *error){NSImage *snapshot=image&&CGImageGetWidth(image)>0&&CGImageGetHeight(image)>0?[[NSImage alloc]initWithCGImage:image size:NSZeroSize]:nil;completion(snapshot,error);}];
}
- (NSString*)captureFailure:(NSError*)error stage:(NSString*)stage {
 NSString *message=@"Screen capture failed. Try again. No message was sent.";
 if([error.domain isEqual:SCStreamErrorDomain])switch(error.code){
 case SCStreamErrorUserDeclined:message=@"Allow Clarity in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Clarity and retry. No message was sent.";break;
 case SCStreamErrorNoDisplayList:case SCStreamErrorNoCaptureSource:message=@"The selected display is unavailable. Move Clarity to a connected display and retry. No message was sent.";break;
 case SCStreamErrorMissingEntitlements:message=@"This Clarity build lacks screen capture entitlements. Reinstall the app. No message was sent.";break;
 case SCStreamErrorFailedApplicationConnectionInvalid:case SCStreamErrorFailedApplicationConnectionInterrupted:message=@"The screen capture service disconnected. Reopen Clarity and retry. No message was sent.";break;
 default:break;
 }
 // Deliberately exclude localizedDescription: it can contain private window/source details.
 self.captureMetadata=@{@"stage":stage,@"errorDomain":error.domain?:@"ClarityCapture",@"errorCode":@(error?error.code:1),@"description":message};return message;
}
- (void)captureDisplay:(CGDirectDisplayID)displayID generation:(NSUInteger)generation completion:(void(^)(NSImage*,NSString*))completion {
 self.captureMetadata=@{@"stage":@"enumeration",@"legacyPreflight":@([self legacyCapturePreflight]),@"displayID":@(displayID)};
 [self shareableContent:^(SCShareableContent *content,NSError *error){dispatch_async(dispatch_get_main_queue(),^{
 if(![self captureCurrent:generation])return;
 if(error){completion(nil,[self captureFailure:error stage:@"enumeration"]);return;}
 SCDisplay *display=nil;for(SCDisplay *candidate in content.displays)if(candidate.displayID==displayID){display=candidate;break;}
 if(!display){completion(nil,[self captureFailure:[NSError errorWithDomain:SCStreamErrorDomain code:SCStreamErrorNoCaptureSource userInfo:nil] stage:@"display-selection"]);return;}
 self.captureWasVisible=self.panel.visible;self.captureWasKey=self.panel.keyWindow;self.autoHidden=YES;[self.panel orderOut:nil];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,150*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
 if(![self captureCurrent:generation])return;
 [self screenshotDisplay:display completion:^(NSImage *snapshot,NSError *captureError){dispatch_async(dispatch_get_main_queue(),^{if(![self captureCurrent:generation])return;[self restoreAutomaticCapture];if(!snapshot||captureError){completion(nil,[self captureFailure:captureError stage:@"screenshot"]);return;}CGImageRef cg=[snapshot CGImageForProposedRect:NULL context:nil hints:nil];if(!cg||!CGImageGetWidth(cg)||!CGImageGetHeight(cg)){completion(nil,[self captureFailure:nil stage:@"empty-image"]);return;}self.captureMetadata=@{@"stage":@"screenshot",@"displayID":@(displayID),@"width":@(CGImageGetWidth(cg)),@"height":@(CGImageGetHeight(cg))};completion(snapshot,nil);});}];
 });
 });}];
}
- (NSTimeInterval)captureTimeout { return 12; }
- (void)diagnoseScreenAccess:(void(^)(NSDictionary*))completion {
 if(self.diagnosing||self.capturing||self.pendingSubmission||self.requestActive){completion(@{@"stage":@"busy",@"description":@"Finish the current request or capture first."});return;}
 self.diagnosing=YES;NSUInteger generation=++self.captureGeneration;BOOL preflight=[self legacyCapturePreflight];NSScreen *screen=self.panel.screen?:NSScreen.screens.firstObject;CGDirectDisplayID display=[screen.deviceDescription[@"NSScreenNumber"]unsignedIntValue];
 void(^finish)(NSDictionary*)=^(NSDictionary *result){if(!self.diagnosing||generation!=self.captureGeneration)return;self.diagnosing=NO;self.diagnosticCancel=nil;++self.captureGeneration;[self restoreAutomaticCapture];NSMutableDictionary *metadata=[result mutableCopy];metadata[@"pid"]=@(getpid());metadata[@"appPath"]=NSBundle.mainBundle.bundlePath;metadata[@"timestamp"]=@([[NSDate date]timeIntervalSince1970]);metadata[@"legacyPreflight"]=@(preflight);metadata[@"displayID"]=@(display);completion(metadata);};
 self.diagnosticCancel=^{finish(@{@"stage":@"canceled",@"description":@"Capture canceled."});};
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,[self captureTimeout]*NSEC_PER_SEC),dispatch_get_main_queue(),^{finish(@{@"stage":@"timeout",@"description":@"Screen capture timed out."});});
 [self captureDisplay:display generation:generation completion:^(NSImage *image,NSString *error){finish(self.captureMetadata?:@{@"stage":@"screenshot",@"description":error?:@"No capture metadata."});}];
}
- (void)importInterview {
 if(self.requestActive||self.pendingSubmission||self.capturing||self.diagnosing||self.importingInterview){[self emit:@"status" data:@{@"message":@"Finish the current response or capture before importing.",@"error":@YES}];return;}
 self.importingInterview=YES;[self emit:@"importState" data:@{@"busy":@YES}];
 NSOpenPanel *picker=[NSOpenPanel openPanel];picker.title=@"Preview interview prep bundle";picker.message=@"Choose an exported Clarity interview JSON bundle. Preview makes no changes and sends nothing.";picker.allowedContentTypes=@[UTTypeJSON];picker.allowsMultipleSelection=NO;picker.canChooseDirectories=NO;
 [picker beginWithCompletionHandler:^(NSModalResponse response){
  if(response!=NSModalResponseOK){self.importingInterview=NO;[self emit:@"importState" data:@{@"busy":@NO}];return;}
  ContextStore *store=[[ContextStore alloc]initWithRoot:self.contextRoot];NSError *error=nil;NSDictionary *candidate=[store previewInterviewBundle:picker.URL.path error:&error];
  if(!candidate){self.importingInterview=NO;[self emit:@"importState" data:@{@"busy":@NO}];[self emit:@"status" data:@{@"message":error.localizedDescription?:@"Invalid interview bundle.",@"error":@YES}];return;}
  NSAlert *preview=[NSAlert new];preview.messageText=@"Import interview prep?";
  NSDictionary *inventory=candidate[@"inventory"];preview.informativeText=[NSString stringWithFormat:@"Version: %@\n%@ documents · %@ bytes\nStories: %@ · Follow-ups: %@ · Questions: %@\nComplete drafts: %@ · Needs your details: %@\nPersonal notes included: %@\n\nThis replaces only the interview pack; the previous pack is retained for rollback. Relevant saved excerpts accompany future behavioral questions to your selected provider. Preview and Cancel send nothing.\n\nSHA-256: %@",candidate[@"version"],candidate[@"documentCount"],candidate[@"textBytes"],inventory[@"stories"]?:@"—",inventory[@"followups"]?:@"—",inventory[@"questions"]?:@"—",inventory[@"completeDrafts"]?:@"—",inventory[@"needsDetails"]?:@"—",[inventory[@"personalNotesIncluded"] boolValue]?@"Yes":@"No",candidate[@"bundleSHA256"]];
  [preview addButtonWithTitle:@"Import"];[preview addButtonWithTitle:@"Cancel"];
  if([preview runModal]==NSAlertFirstButtonReturn){NSDictionary *result=[store importInterviewCandidate:candidate confirmedSHA256:candidate[@"bundleSHA256"] error:&error];if(result){[self.client resetContext];self.capture=nil;self.ocr=nil;[self emit:@"captureRemoved" data:nil];[self emit:@"interviewImported" data:result];}else [self emit:@"status" data:@{@"message":error.localizedDescription?:@"Import failed; previous pack preserved.",@"error":@YES}];}
  self.importingInterview=NO;[self emit:@"importState" data:@{@"busy":@NO}];
 }];
}
- (void)newSession {
 [self cancelPendingCapture];[self.client cancel];self.requestActive=NO;[self.client resetContext];self.capture=nil;self.ocr=nil;
 [self emit:@"captureRemoved" data:nil];[self emit:@"status" data:@{@"message":@"New session. Conversation cleared; selected workspace retained. Saved background notes remain."}];
}
- (void)contextCommandResult:(NSDictionary*)status {
 NSMutableDictionary *result=[status mutableCopy];result[@"ok"]=[status[@"error"]boolValue]?@NO:@YES;result[@"id"]=self.contextCommandID?:@"";result[@"mode"]=[self.client contextStatus][@"mode"]?:@"auto";
 [self emit:@"contextCommandResult" data:result];
}
- (void)handleContextCommand:(id)value {
 if(![value isKindOfClass:NSString.class]||[value length]>60000){[self contextCommandResult:@{@"message":@"Use /context auto|proplane|coding|design|interview, /context, or /context add PACK TEXT.",@"error":@YES}];return;}
 NSString *command=[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
 if(self.requestActive||self.pendingSubmission||self.capturing||self.diagnosing||self.importingInterview){[self contextCommandResult:@{@"message":@"Stop the current response or capture before changing context.",@"error":@YES}];return;}
 if([command isEqual:@"/context"]){NSDictionary *status=[self.client contextStatus];NSString *message=status[@"message"];if(![message isKindOfClass:NSString.class]){NSData *json=[NSJSONSerialization dataWithJSONObject:status?:@{} options:0 error:nil];message=[[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding];}[self contextCommandResult:@{@"message":message?:@"Context: auto."}];return;}
 NSRegularExpression *modePattern=[NSRegularExpression regularExpressionWithPattern:@"^/context[ \t]+(auto|proplane|coding|design|interview)$" options:0 error:nil];
 NSTextCheckingResult *match=[modePattern firstMatchInString:command options:0 range:NSMakeRange(0,command.length)];
 if(match){NSString *mode=[command substringWithRange:[match rangeAtIndex:1]];[self.client setContextOverride:mode];if(!self.contextRoot)[NSUserDefaults.standardUserDefaults setObject:mode forKey:@"workspaceMode"];self.capture=nil;self.ocr=nil;[self emit:@"captureRemoved" data:nil];[self contextCommandResult:@{@"message":[NSString stringWithFormat:@"Context: %@. Saved background stays available for applicable questions.",mode]}];return;}
 NSRegularExpression *notePattern=[NSRegularExpression regularExpressionWithPattern:@"^/context[ \t]+add[ \t]+(proplane|design)[ \t]+([\\s\\S]+)$" options:0 error:nil];
 match=[notePattern firstMatchInString:command options:0 range:NSMakeRange(0,command.length)];
 if(match){NSString *pack=[command substringWithRange:[match rangeAtIndex:1]],*note=[command substringWithRange:[match rangeAtIndex:2]];NSError *error=nil;NSDictionary *saved=[[[ContextStore alloc]initWithRoot:self.contextRoot]addNote:note pack:pack error:&error];[self contextCommandResult:@{@"message":saved?@"Background note saved locally. Relevant excerpts accompany future applicable questions to your selected provider. No screenshot or model request was made.":(error.localizedDescription?:@"Could not save that note. Repair the context pack and try again."),@"error":@(saved==nil)}];return;}
 [self contextCommandResult:@{@"message":@"Use /context auto|proplane|coding|design|interview, /context, or /context add proplane|design TEXT.",@"error":@YES}];
}
- (void)startRequest:(NSDictionary*)request settings:(NSDictionary*)settings image:(NSString*)image ocr:(NSString*)ocr source:(NSString*)source {
 NSMutableDictionary *requestSettings=[settings mutableCopy];requestSettings[@"meetingContext"]=[request[@"meetingContext"] isKindOfClass:NSString.class]?request[@"meetingContext"]:@"";requestSettings[@"meetingContextRequired"]=[request[@"meetingContextRequired"] boolValue]?@YES:@NO;
 if(image)[self emit:@"requestCapture" data:@{@"id":request[@"requestId"],@"dataURL":image,@"source":source,@"ocrOnly":@([settings[@"provider"]isEqual:@"ollama"])}];
 self.requestActive=YES;__weak App *weak=self;[self.client startWithSettings:requestSettings key:request[@"nativeKey"]?:[self key] text:request[@"text"] language:request[@"language"] mode:request[@"mode"] image:image ocr:ocr?:@"" requestID:request[@"requestId"] event:^(NSString *type,NSDictionary *payload){if([@[@"done",@"error",@"canceled"]containsObject:type])weak.requestActive=NO;if([type isEqual:@"error"]&&[settings[@"provider"] isEqual:@"chatgpt"])[weak emit:@"settings" data:[weak settings]];if([type isEqual:@"started"]&&image&&[weak.capture isEqual:image]){weak.capture=nil;weak.ocr=nil;[weak emit:@"captureRemoved" data:nil];}[weak emit:type data:payload];}];
}
- (void)submitRequest:(NSDictionary*)request {
 NSString *text=request[@"text"],*language=request[@"language"],*mode=request[@"mode"],*rid=request[@"requestId"];if(![rid isKindOfClass:NSString.class]||!rid.length||rid.length>100)return;
 if(![text isKindOfClass:NSString.class]||text.length>60000||![language isKindOfClass:NSString.class]||language.length>100||![@[@"fast",@"think"]containsObject:mode]){[self emit:@"error" data:@{@"id":rid,@"message":@"Enter a task under 60,000 characters with a valid language and mode."}];return;}
 NSString *command=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
 if([command isEqual:@"/clear"]||[command isEqual:@"/new"]){[self newSession];[self emit:@"done" data:@{@"id":rid,@"text":@"New session. Selected workspace retained; saved notes remain."}];return;}
 if([command isEqual:@"/context"]||([command hasPrefix:@"/context"]&&command.length>8&&[NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[command characterAtIndex:8]])){[self handleContextCommand:command];[self emit:@"done" data:@{@"id":rid,@"text":@"Context command handled locally. See status for the result."}];return;}
 if(self.capturing||self.pendingSubmission||self.diagnosing||self.importingInterview){[self emit:@"error" data:@{@"id":rid,@"message":@"Finish the current capture before sending."}];return;}
 // Freeze speech at Send, before settings/Keychain work or a delayed capture.
 NSString *snapshot=[command hasPrefix:@"/"]?@"":[self recentMeetingContext];BOOL meetingRequired=!text.length;
 if(!text.length){if(!snapshot.length){[self emit:@"error" data:@{@"id":rid,@"message":@"No recent speech is available. Say your question or type a message before sending."}];return;}text=@"Help me answer the latest question in the recent meeting transcript.";}
 // Keep optional speech separate until the provider knows its full instruction/OCR budget.
 NSString *meeting=snapshot.length>6000?[snapshot substringFromIndex:snapshot.length-6000]:snapshot;
 NSDictionary *settings=[[self settings] copy];[self emit:@"settings" data:settings];NSString *key=[self key];NSString *configurationError=[ProviderClient validateSettings:settings key:key mode:mode];if(configurationError){[self emit:@"error" data:@{@"id":rid,@"message":configurationError}];return;}
 request=@{@"text":text,@"language":language,@"mode":mode,@"requestId":rid,@"nativeKey":key,@"meetingContext":meeting,@"meetingContextRequired":meetingRequired?@YES:@NO};
 if(self.capture){[self startRequest:request settings:settings image:self.capture ocr:self.ocr source:@"manual"];return;}
 if([[[self.client contextStatus] objectForKey:@"mode"] isEqual:@"interview"]){[self startRequest:request settings:settings image:nil ocr:@"" source:@"text"];return;}
 self.pendingSubmission=request.copy;NSUInteger generation=++self.captureGeneration;NSScreen *screen=self.panel.screen?:NSScreen.screens.firstObject;CGDirectDisplayID displayID=[screen.deviceDescription[@"NSScreenNumber"]unsignedIntValue];NSString *source=[NSString stringWithFormat:@"Screen: %@",screen.localizedName?:@"current display"];
 [self emit:@"status" data:@{@"id":rid,@"message":@"Capturing this screen…"}];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,[self captureTimeout]*NSEC_PER_SEC),dispatch_get_main_queue(),^{if(generation!=self.captureGeneration||!self.pendingSubmission)return;self.pendingSubmission=nil;++self.captureGeneration;[self restoreAutomaticCapture];[self emit:@"error" data:@{@"id":rid,@"message":@"Screen capture timed out. No message was sent. Try again."}];});
 [self captureDisplay:displayID generation:generation completion:^(NSImage *image,NSString *error){
 if(generation!=self.captureGeneration||!self.pendingSubmission)return;
 if(!image){self.pendingSubmission=nil;++self.captureGeneration;[self restoreAutomaticCapture];[self emit:@"error" data:@{@"id":rid,@"message":error?:@"Screen capture failed. No message was sent."}];return;}
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool{NSDictionary *prepared=[self prepareImage:image];dispatch_async(dispatch_get_main_queue(),^{if(generation!=self.captureGeneration||!self.pendingSubmission)return;self.pendingSubmission=nil;++self.captureGeneration;if(!prepared){[self emit:@"error" data:@{@"id":rid,@"message":@"The captured screen exceeded the image limit. Use /capture for a smaller region. No message was sent."}];return;}[self startRequest:request settings:settings image:prepared[@"dataURL"] ocr:prepared[@"ocr"] source:source];});}});
 }];
}
- (void)captureScreen {
 if(self.diagnosing||self.capturing||self.pendingSubmission)return;
 self.diagnosing=YES;NSUInteger generation=++self.captureGeneration;
 CGDirectDisplayID display=[(self.panel.screen?:NSScreen.screens.firstObject).deviceDescription[@"NSScreenNumber"]unsignedIntValue];
 void(^finish)(NSImage*,NSString*)=^(NSImage *image,NSString *error){if(!self.diagnosing||generation!=self.captureGeneration)return;self.diagnosing=NO;self.diagnosticCancel=nil;++self.captureGeneration;[self restoreAutomaticCapture];if(!image){[self emit:[error isEqual:@"Capture canceled. Nothing was attached."]?@"status":@"error" data:@{@"message":error?:@"Screen capture did not complete."}];return;}[self selectScreenRegion];};
 self.diagnosticCancel=^{finish(nil,@"Capture canceled. Nothing was attached.");};
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,[self captureTimeout]*NSEC_PER_SEC),dispatch_get_main_queue(),^{finish(nil,@"Screen capture timed out. Try again.");});
 [self captureDisplay:display generation:generation completion:finish];
}
- (void)selectScreenRegion {
 if(self.pendingSubmission){[self emit:@"status" data:@{@"message":@"Finish or stop the current screen capture first."}];return;}if(self.capturing)return;self.capturing=YES;NSUInteger generation=++self.captureGeneration;[self emit:@"status" data:@{@"message":@"Select a screen area. Escape cancels."}];BOOL visible=self.panel.visible;BOOL wasKey=self.panel.keyWindow;[self.panel orderOut:nil];

 NSString*path=[NSTemporaryDirectory()stringByAppendingPathComponent:[NSString stringWithFormat:@"clarity-%@.png",NSUUID.UUID.UUIDString]];NSTask*task=[NSTask new];task.executableURL=[NSURL fileURLWithPath:@"/usr/sbin/screencapture"];task.arguments=@[@"-i",@"-x",path];self.captureTask=task;self.capturePath=path;
 __weak App*weak=self;task.terminationHandler=^(NSTask*t){dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool{NSData*raw=[NSData dataWithContentsOfFile:path];[[NSFileManager defaultManager]removeItemAtPath:path error:nil];NSImage*image=raw?[[NSImage alloc]initWithData:raw]:nil;NSString*encoded=nil;NSString*ocr=@"";if(image){NSBitmapImageRep*rep=[NSBitmapImageRep imageRepWithData:raw];CGFloat scale=MIN(1.0,1920.0/MAX(rep.pixelsWide,rep.pixelsHigh));NSSize size=NSMakeSize(rep.pixelsWide*scale,rep.pixelsHigh*scale);NSImage*resized=[[NSImage alloc]initWithSize:size];[resized lockFocus];[image drawInRect:NSMakeRect(0,0,size.width,size.height)];[resized unlockFocus];NSBitmapImageRep*out=[NSBitmapImageRep imageRepWithData:resized.TIFFRepresentation];NSData*jpeg=[out representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@0.8}];if(jpeg.length<=5000000){encoded=[@"data:image/jpeg;base64," stringByAppendingString:[jpeg base64EncodedStringWithOptions:0]];VNRecognizeTextRequest*r=[VNRecognizeTextRequest new];r.recognitionLevel=VNRequestTextRecognitionLevelAccurate;VNImageRequestHandler*h=[[VNImageRequestHandler alloc]initWithData:jpeg options:@{}];if([h performRequests:@[r] error:nil]){NSMutableArray*lines=[NSMutableArray new];for(VNRecognizedTextObservation*o in r.results){NSString*text=[o topCandidates:1].firstObject.string;if(text)[lines addObject:text];}ocr=[lines componentsJoinedByString:@"\n"];}}}dispatch_async(dispatch_get_main_queue(),^{App*self=weak;if(!self||generation!=self.captureGeneration||self.captureTask!=t)return;self.capturing=NO;self.captureTask=nil;self.capturePath=nil;if(visible){[self.panel orderFront:nil];if(wasKey&&NSApp.active)[self.panel makeKeyWindow];}if(encoded){self.capture=encoded;self.ocr=ocr;[self emit:@"capture" data:@{@"dataURL":encoded,@"ocrText":ocr}];}else [self emit:@"status" data:@{@"message":image?@"Capture exceeded the 5 MB limit. Select a smaller area.":@"Capture did not complete. Nothing was attached."}];});}});};
 NSError*error=nil;if(![task launchAndReturnError:&error]){self.capturing=NO;self.captureTask=nil;self.capturePath=nil;[[NSFileManager defaultManager]removeItemAtPath:path error:nil];if(visible){[self.panel orderFront:nil];if(wasKey&&NSApp.active)[self.panel makeKeyWindow];}[self emit:@"error" data:@{@"message":@"Screen capture could not start."}];}
}
@end
static int diagnoseInstalledProcess(void) {
 NSString *expected=[NSHomeDirectory() stringByAppendingPathComponent:@"Applications/Clarity.app/Contents/MacOS/Clarity"];
 if(![[NSBundle.mainBundle.executablePath stringByResolvingSymlinksInPath]isEqual:expected.stringByResolvingSymlinksInPath]){fputs("Run the installed ~/Applications/Clarity.app executable.\n",stderr);return 2;}
 int fd=socket(AF_UNIX,SOCK_STREAM,0);struct sockaddr_un address={0};address.sun_family=AF_UNIX;strlcpy(address.sun_path,DiagnosticSocketPath().fileSystemRepresentation,sizeof(address.sun_path));struct timeval timeout={16,0};setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));int noSig=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&noSig,sizeof(noSig));
 if(connect(fd,(struct sockaddr*)&address,sizeof(address))||!DiagnosticPeer(fd)){close(fd);fputs("Open the installed Clarity app first; its verified diagnostic endpoint is unavailable.\n",stderr);return 2;}
 if(write(fd,"diagnose-screen-access",22)!=22){close(fd);return 2;}NSMutableData *response=[NSMutableData new];char bytes[4096];ssize_t count;while((count=read(fd,bytes,sizeof(bytes)))>0){[response appendBytes:bytes length:count];if(response.length>16384){close(fd);return 2;}}close(fd);if(!response.length){fputs("Installed app diagnostic timed out.\n",stderr);return 2;}fwrite(response.bytes,1,response.length,stdout);puts("");return 0;
}
static int interviewCLI(int argc,const char *argv[]) {
 NSString *option=@(argv[1]);ContextStore *store=[[ContextStore alloc]initWithRoot:nil];NSError *error=nil;id result=nil;
 if([option isEqual:@"--interview-preview"]&&argc==3)result=[store previewInterviewBundle:@(argv[2]) error:&error];
 else if([option isEqual:@"--interview-import"]&&argc==4){NSDictionary *candidate=[store previewInterviewBundle:@(argv[2]) error:&error];if(candidate)result=[store importInterviewCandidate:candidate confirmedSHA256:@(argv[3]) error:&error];}
 else if([option isEqual:@"--interview-rollback"]&&argc==2){if([store rollbackInterview:&error])result=@{@"restored":@YES,@"pack":@"interview"};}
 else {fputs("Usage: Clarity --interview-preview FILE.json | --interview-import FILE.json PREVIEW_SHA256 | --interview-rollback\n",stderr);return 2;}
 if(!result){fprintf(stderr,"%s\n",(error.localizedDescription?:@"Interview operation failed.").UTF8String);return 2;}
 NSMutableDictionary *safe=[result mutableCopy];[safe removeObjectForKey:@"documents"]; // preview reports inventory, not private scripts
 NSData *json=[NSJSONSerialization dataWithJSONObject:safe options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];puts([[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding].UTF8String);return 0;
}
static int contextCLI(int argc,const char *argv[]) {
 NSString *option=@(argv[1]);
 if([option isEqual:@"--context-path"]&&argc==2){puts(ContextStore.defaultRoot.UTF8String);return 0;}
 BOOL list=[option isEqual:@"--context-list"]&&argc==2,import=[option isEqual:@"--context-import"]&&argc==4,note=[option isEqual:@"--context-note"]&&argc==3,remove=[option isEqual:@"--context-remove"]&&argc==4;
 if(!list&&!import&&!note&&!remove){fputs("Usage: Clarity --context-path | --context-list | --context-import PACK FILE.md | --context-note PACK (stdin) | --context-remove PACK ID\nPacks: proplane, design. Relevant saved excerpts accompany future applicable questions to the selected provider. Import and note perform no network request.\n",stderr);return 2;}
 ContextStore *store=[[ContextStore alloc]initWithRoot:nil];NSError *error=nil;id result=nil;
 if(list)result=[store listWithError:&error];
 else if(import)result=[store importFile:@(argv[3]) pack:@(argv[2]) error:&error];
 else if(remove){if([store removeSource:@(argv[3]) pack:@(argv[2]) error:&error])result=@{@"removed":@(argv[3]),@"pack":@(argv[2])};}
 else {
  NSMutableData *input=[NSMutableData new];while(input.length<=131072){NSData *part=[NSFileHandle.fileHandleWithStandardInput readDataOfLength:MIN((NSUInteger)4096,131073-input.length)];if(!part.length)break;[input appendData:part];}
  NSString *text=input.length<=131072?[[NSString alloc]initWithData:input encoding:NSUTF8StringEncoding]:nil;
  if(!text){fputs("Expected UTF-8 note on stdin, at most 128 KiB.\n",stderr);return 2;}
  result=[store addNote:text pack:@(argv[2]) error:&error];
 }
 if(!result){fprintf(stderr,"%s\n",(error.localizedDescription?:@"Context operation failed. Repair the pack and try again.").UTF8String);return 2;}
 NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil];puts([[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
 if(import||note)puts("Saved locally. Relevant excerpts accompany future applicable questions to the selected provider. No network request was made.");return 0;
}
static int configure(int argc,const char *argv[]) {
 if(argc<2)return -1;NSString *option=@(argv[1]);if([option hasPrefix:@"--interview-"])return interviewCLI(argc,argv);if([option hasPrefix:@"--context-"])return contextCLI(argc,argv);if([option isEqual:@"--diagnose-screen-access"]&&argc==2)return diagnoseInstalledProcess();if([option isEqual:@"--qa-snapshot"]&&argc==3&&[@(argv[2])isAbsolutePath])return -1;NSUserDefaults *defaults=[[NSUserDefaults alloc]initWithSuiteName:@"local.clarity.overlay"];
 if([option isEqual:@"--chatgpt-status"]||[option isEqual:@"--chatgpt-accounts"]){NSDictionary *status=@{@"connected":@([ChatGPTAuth.shared hasCredentials]),@"accounts":[ChatGPTAuth.shared accounts]};NSData *json=[NSJSONSerialization dataWithJSONObject:status options:NSJSONWritingPrettyPrinted error:nil];puts([[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding].UTF8String);return 0;}
 if([option isEqual:@"--chatgpt-select"]&&argc==3){for(NSRunningApplication *running in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"local.clarity.overlay"]){if(running.processIdentifier!=NSProcessInfo.processInfo.processIdentifier){[NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.clarity.selectAccount" object:nil userInfo:@{@"id":@(argv[2])} deliverImmediately:YES];puts("Account selection requested in Clarity.");return 0;}}NSError *error=nil;if(![ChatGPTAuth.shared selectAccount:@(argv[2]) error:&error]){fputs("Could not select that Clarity ChatGPT registration.\n",stderr);return 2;}[NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.clarity.accountChanged" object:nil];puts("ChatGPT account selected. Refresh models in the app menu.");return 0;}
 if([option isEqual:@"--connect-chatgpt"]||[option isEqual:@"--chatgpt-add-account"]){for(NSRunningApplication *running in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"local.clarity.overlay"]){if(running.processIdentifier!=NSProcessInfo.processInfo.processIdentifier){[NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.clarity.connectChatGPT" object:nil userInfo:@{@"add":@([option isEqual:@"--chatgpt-add-account"])} deliverImmediately:YES];return 0;}}return -1;}
 if([option isEqual:@"--configure"]&&argc==3){NSData *data=[NSData dataWithContentsOfFile:@(argv[2])];NSError *error=nil;id value=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:&error]:nil;if(![value isKindOfClass:NSDictionary.class]){fprintf(stderr,"Expected a JSON object file.\n");return 2;}NSDictionary *config=value;NSSet *allowed=[NSSet setWithArray:@[@"provider",@"endpoint",@"fastModel",@"thinkModel",@"ollamaThink",@"chatgptFastModel",@"chatgptThinkModel"]];for(NSString *key in config){id val=config[key];if(![allowed containsObject:key]||([key isEqual:@"ollamaThink"]?![val isKindOfClass:NSNumber.class]:(![val isKindOfClass:NSString.class]||[val length]>4096||![val length]))){fprintf(stderr,"Invalid configuration key or value.\n");return 2;}}
 NSString *provider=config[@"provider"]?:[defaults stringForKey:@"provider"]?:@"openai";if(![@[@"openai",@"ollama",@"chatgpt"]containsObject:provider]){fprintf(stderr,"Provider must be openai, ollama or chatgpt.\n");return 2;}NSString *endpoint=config[@"endpoint"]?:[defaults stringForKey:@"endpoint"]?:@"https://api.openai.com/v1/responses";NSString *problem=[provider isEqual:@"chatgpt"]?nil:[ProviderClient validateEndpoint:endpoint];if(problem){fprintf(stderr,"%s\n",problem.UTF8String);return 2;}for(NSString *key in config)[defaults setObject:config[key] forKey:key];[defaults synchronize];puts("Configuration saved. Applies to the next request; use /new to clear context.");return 0;
 }
 if([option isEqual:@"--set-key"]||[option isEqual:@"--clear-key"]){NSMutableDictionary *query=[@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,(__bridge id)kSecAttrService:@"local.clarity.overlay",(__bridge id)kSecAttrAccount:@"openai"}mutableCopy];OSStatus result;if([option isEqual:@"--clear-key"]){result=SecItemDelete((__bridge CFDictionaryRef)query);if(result==errSecItemNotFound)result=errSecSuccess;}else{NSData *input=[NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile];NSString *key=[[[NSString alloc]initWithData:input encoding:NSUTF8StringEncoding]stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];if(!key.length||key.length>4096){fprintf(stderr,"Expected a nonempty key on stdin, at most 4096 characters.\n");return 2;}NSData *data=[key dataUsingEncoding:NSUTF8StringEncoding];result=SecItemUpdate((__bridge CFDictionaryRef)query,(__bridge CFDictionaryRef)@{(__bridge id)kSecValueData:data});if(result==errSecItemNotFound){query[(__bridge id)kSecValueData]=data;result=SecItemAdd((__bridge CFDictionaryRef)query,NULL);}}if(result!=errSecSuccess){fprintf(stderr,"Keychain operation failed (%d).\n",(int)result);return 1;}puts("Keychain updated.");return 0;}
 fprintf(stderr,"Usage: Clarity --configure FILE.json | --set-key (stdin) | --clear-key | --connect-chatgpt | --chatgpt-status | --chatgpt-accounts | --chatgpt-select ID | --chatgpt-add-account\n");return 2;
}
// Explicit synthetic provider check. Never captures the desktop or starts OAuth.
static int chatGPTSmoke(BOOL activate) {
 if(![ChatGPTAuth.shared canResolveAccessToken]){fputs("Connect Clarity with ChatGPT first. No request was sent.\n",stderr);return 2;}
 NSDictionary *selection=[ChatGPTAuth.shared selectionSnapshot];
 App *configuration=[App new];NSDictionary *settings=[[configuration settings] copy];
 NSString *image=@"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAzUlEQVR4nO3TQQ4CMRADwfz/082JAxKBJfGMCdgPmHRptYPDN9wBuwvAvQDcC8C9/wAM0wIIIIAAfgTQszXGtwCWP0IAip39D+zUE8DuNuvxAvbrCWB9knpcAFU9AaxMWE8/QFtPAB8+pq6nE1BRTwCXn6mppwcwqz8eoDkuufLqgcp6Anh3vbieUkBDPQHM77bUUwRoqyeAZxcb65EDmusJ4PFWez1CgKWeAO5XTPVIAMZ6AjDXswmY1R8PUMVdauh8rGIBuBeAewG4dwNrS7N/cksEjgAAAABJRU5ErkJggg==";
 NSDictionary *check=[ProviderClient verifyChatGPTSelection:selection settings:settings image:image];
 for(NSDictionary *result in check[@"results"])puts([[NSString alloc]initWithData:[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
 if([check[@"error"] length]){fprintf(stderr,"%s\n",[check[@"error"] UTF8String]);return 1;}
 NSDictionary *catalog=check[@"catalog"];
 BOOL success=[catalog[@"selection"] isEqual:selection]&&[ChatGPTAuth.shared performIfSelectionCurrent:selection action:^{
 NSUserDefaults *d=NSUserDefaults.standardUserDefaults;[d synchronize];NSMutableDictionary *catalogs=[[d dictionaryForKey:@"chatgptCatalogs"]?:@{} mutableCopy];catalogs[catalog[@"registrationID"]]=catalog[@"models"];[d setObject:catalogs forKey:@"chatgptCatalogs"];if(activate)[d setObject:@"chatgpt" forKey:@"provider"];[d synchronize];
 }];
 if(success)puts(activate?"Verified both modes; ChatGPT provider activated.":"Verified both modes; provider setting unchanged.");
 else fputs("The selected ChatGPT account changed. Provider was not activated. Retry the check.\n",stderr);
 return success?0:1;
}
// Explicit, bounded local capture diagnostic. Never sends speech to a model or prints it.
static int audioCaptureSmoke(void) {
 NSApplicationLoad();
 __block NSDictionary *last=@{};__block BOOL started=NO;__block double recordedAt=0;
 AudioTranscriber *audio=[[AudioTranscriber alloc]initWithEvent:^(NSString *type,NSDictionary *payload){
  if(![type isEqual:@"audioStatus"])return;last=[payload copy];
  if([payload[@"state"] isEqual:@"recording"]&&!started){started=YES;recordedAt=NSProcessInfo.processInfo.systemUptime;}
 }];
 double began=NSProcessInfo.processInfo.systemUptime,deadline=began+20;NSString *failure=nil;NSDictionary *observed=nil;double seconds=0;
 @try {
  [audio startWithSource:@"both" locale:@"en-US"];
  while(NSProcessInfo.processInfo.systemUptime<deadline){
   double now=NSProcessInfo.processInfo.systemUptime;NSString *state=last[@"state"];
   if([state isEqual:@"error"]||(started&&![state isEqual:@"recording"]))break;
   if(started&&now-recordedAt>=5)break;
   if(!started&&now-began>=15)break;
   [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
  }
  observed=[[audio status] copy];seconds=started?MAX(0,NSProcessInfo.processInfo.systemUptime-recordedAt):0;
  if(!started)failure=observed[@"message"]?:@"Audio did not start within 15 seconds.";
  else if(![observed[@"state"] isEqual:@"recording"]||seconds<4.9)failure=observed[@"message"]?:@"Audio stopped before the five-second check completed.";
  else if(![observed[@"source"] isEqual:@"both"])failure=@"Combined capture is unavailable; only one audio source started.";
 } @catch(NSException *exception){failure=@"Native audio capture raised an exception.";}
 @finally{[audio stop];[audio shutdown];}
 NSDictionary *result=@{@"started":started?@YES:@NO,@"source":observed[@"source"]?:last[@"source"]?:@"both",@"state":observed[@"state"]?:last[@"state"]?:@"error",@"error":failure?:@"",@"statusmessage":observed[@"message"]?:@"",@"seconds":@(seconds)};
 NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:nil];puts([[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
 return failure?1:0;
}
int main(int argc,const char*argv[]){@autoreleasepool{if(argc>=2&&strcmp(argv[1],"--audio-capture-smoke")==0){if(argc!=2)return 2;return audioCaptureSmoke();}if(argc>=2&&strcmp(argv[1],"--chatgpt-smoke")==0){if(argc>3||(argc==3&&strcmp(argv[2],"--activate")!=0))return 2;return chatGPTSmoke(argc==3);}int result=configure(argc,argv);if(result>=0)return result;NSApplication*app=NSApplication.sharedApplication;App*delegate=[App new];delegate.connectChatGPTOnLaunch=argc==2&&(strcmp(argv[1],"--connect-chatgpt")==0||strcmp(argv[1],"--chatgpt-add-account")==0);delegate.addChatGPTOnLaunch=argc==2&&strcmp(argv[1],"--chatgpt-add-account")==0;if(argc==3&&strcmp(argv[1],"--qa-snapshot")==0)delegate.qaSnapshot=@(argv[2]);app.delegate=delegate;[app run];}return 0;}
