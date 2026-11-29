#import <Foundation/Foundation.h>
#import "../Sources/ContextStore.h"
#import <sys/stat.h>
#import <unistd.h>
static void Check(BOOL condition,NSString *message){if(!condition)@throw [NSException exceptionWithName:@"ContextHardening" reason:message userInfo:nil];}
static void Write(NSString *path,NSString *text){Check([[text dataUsingEncoding:NSUTF8StringEncoding]writeToFile:path options:NSDataWritingAtomic error:nil],@"fixture write");chmod(path.fileSystemRepresentation,0600);}
int main(void){@autoreleasepool{NSString *fixture=[NSTemporaryDirectory()stringByAppendingPathComponent:NSUUID.UUID.UUIDString];int result=0;@try{
 [NSFileManager.defaultManager createDirectoryAtPath:fixture withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];chmod(fixture.fileSystemRepresentation,0700);
 ContextStore *store=[[ContextStore alloc]initWithRoot:[fixture stringByAppendingPathComponent:@"contexts"]];NSError *error=nil;NSString *path=[fixture stringByAppendingPathComponent:@"safe.md"];
 Write(path,@"ProPlane synthetic safe hardening fact.\n");Check([store importFile:path pack:@"proplane" error:&error]!=nil,@"baseline import");
 NSString *newline=[fixture stringByAppendingPathComponent:@"newline.md\n"];Write(newline,@"Synthetic fact");Check([store importFile:newline pack:@"proplane" error:&error]==nil,@"trailing newline filename rejected");
 NSString *fifo=[fixture stringByAppendingPathComponent:@"fifo.md"];Check(mkfifo(fifo.fileSystemRepresentation,0600)==0,@"FIFO fixture");alarm(3);Check([store importFile:fifo pack:@"proplane" error:&error]==nil,@"FIFO import immediately rejected");alarm(0);
 NSString *pack=[store.root stringByAppendingPathComponent:@"proplane"],*metadata=[pack stringByAppendingPathComponent:@".provenance.json"];
 Check([NSFileManager.defaultManager removeItemAtPath:metadata error:nil],@"remove metadata for link fixture");Check([NSFileManager.defaultManager createSymbolicLinkAtPath:metadata withDestinationPath:path error:nil],@"metadata link fixture");error=nil;Check([store listWithError:&error]==nil&&error!=nil,@"metadata links refused on read");
 [NSFileManager.defaultManager removeItemAtPath:metadata error:nil];Check(mkfifo(metadata.fileSystemRepresentation,0600)==0,@"metadata FIFO fixture");alarm(3);error=nil;Check([store listWithError:&error]==nil&&error!=nil,@"metadata FIFO immediately rejected");alarm(0);
 [NSFileManager.defaultManager removeItemAtPath:metadata error:nil];Write(metadata,@"malformed JSON");error=nil;Check([store listWithError:&error]==nil&&error!=nil,@"malformed metadata refused");
 Write(metadata,@"{}");Check([store listWithError:&error].count==1,@"metadata repair restores source");
 NSString *storedFIFO=[pack stringByAppendingPathComponent:@"stored-fifo.md"];Check(mkfifo(storedFIFO.fileSystemRepresentation,0600)==0,@"stored FIFO fixture");alarm(3);error=nil;Check([store listWithError:&error]==nil&&error!=nil,@"stored FIFO immediately rejected");alarm(0);unlink(storedFIFO.fileSystemRepresentation);
 NSArray *secretFixtures=@[@"api_key=abcdefghijklmnop",@"access_token='abcdefghijklmnop'",@"client_secret: abcdefghijklmnop",@"password=abcdefghijklmnop",@"Bearer abcdefghijklmnopqrstuvwxyz123456",@"ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ123456",@"AKIAABCDEFGHIJKLMNOP",@"sk-ABCDEFGHIJKLMNOPQRST",@"-----BEGIN OPENSSH PRIVATE KEY-----\nsynthetic\n-----END OPENSSH PRIVATE KEY-----"];
 for(NSString *secret in secretFixtures){error=nil;Check([store addNote:secret pack:@"proplane" error:&error]==nil&&error!=nil,@"all credential scanner marker alternatives remain rejected");}
 chmod(path.fileSystemRepresentation,0644); // external selected files can be readable; saved copies must stay private.
 Check([store importFile:path pack:@"proplane" error:&error]!=nil,@"owner external regular source may use normal read permissions");
 chmod([[pack stringByAppendingPathComponent:@"safe.md"]fileSystemRepresentation],0644);error=nil;Check([store listWithError:&error]==nil&&error!=nil,@"nonprivate saved file excluded");
 puts("context hardening: newline names, FIFO nonblocking reads, provenance links/UTF8-JSON repair and private saved permissions passed");
 }@catch(NSException *exception){fprintf(stderr,"FAIL %s\n",exception.reason.UTF8String);result=1;}@finally{alarm(0);[NSFileManager.defaultManager removeItemAtPath:fixture error:nil];}return result;}}
