#import <Foundation/Foundation.h>
#import "../Sources/ProviderClient.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Private parser surface used by focused parser checks in --self-test mode.
@interface PCStreamParser : NSObject
- (instancetype)initWithKind:(NSString *)kind text:(void (^)(NSString *))text terminal:(void (^)(NSString *, NSString *))terminal;
- (void)appendData:(NSData *)data;
- (void)finish;
@end

static void PCRequire(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static BOOL PCContains(NSString *string, NSString *part) {
    return [string rangeOfString:part].location != NSNotFound;
}

static void RunSelfTests(void) {
    PCRequire([ProviderClient validateEndpoint:@"https://api.example.test/v1"] == nil, @"HTTPS endpoint should pass");
    PCRequire([ProviderClient validateEndpoint:@"http://localhost:11434"] == nil, @"localhost HTTP should pass");
    PCRequire([ProviderClient validateEndpoint:@"http://127.0.0.1:11434"] == nil, @"IPv4 loopback HTTP should pass");
    PCRequire([ProviderClient validateEndpoint:@"http://[::1]:11434"] == nil, @"IPv6 loopback HTTP should pass");
    PCRequire([ProviderClient validateEndpoint:@"http://example.test"] != nil, @"remote HTTP should fail");
    PCRequire([ProviderClient validateEndpoint:@"https://user:pass@example.test"] != nil, @"credentials should fail");
    PCRequire([ProviderClient validateEndpoint:@"https://example.test/path?token=x"] != nil, @"query parameters should fail");
    PCRequire([ProviderClient validateEndpoint:@"https://example.test/path#fragment"] != nil, @"fragments should fail");

    NSString *prompt = ProviderClient.instructions;
    PCRequire(PCContains(prompt, @"2–3 concise sentences"), @"prompt must state decomposition contract");
    PCRequire(PCContains(prompt, @"Do not provide brute-force code"), @"prompt must prohibit brute-force code");
    PCRequire(PCContains(prompt, @"fenced code block"), @"prompt must require complete fenced implementation");
    PCRequire(PCContains(prompt, @"do not expose hidden internal reasoning"), @"prompt must protect hidden reasoning");

    NSMutableString *output = [NSMutableString string];
    __block NSString *terminalKind = nil;
    PCStreamParser *sse = [[PCStreamParser alloc] initWithKind:@"sse" text:^(NSString *piece) { [output appendString:piece]; } terminal:^(NSString *kind, NSString *message) { terminalKind = kind; }];
    NSString *record = @"event: response.output_text.delta\r\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"cafè 🧠\"}\r\n\r\nevent: response.completed\r\ndata: {\"type\":\"response.completed\"}\r\n\r\n";
    NSData *bytes = [record dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *raw = bytes.bytes;
    NSUInteger split = 0;
    for (NSUInteger i = 0; i + 1 < bytes.length; i++) {
        if (raw[i] == 0xC3) { split = i + 1; break; }
    }
    PCRequire(split > 0, @"test record includes multibyte UTF-8");
    [sse appendData:[bytes subdataWithRange:NSMakeRange(0, split)]];
    [sse appendData:[bytes subdataWithRange:NSMakeRange(split, bytes.length - split)]];
    [sse finish];
    PCRequire([output isEqualToString:@"cafè 🧠"], @"SSE parser should handle CRLF and fragmented UTF-8");
    PCRequire([terminalKind isEqualToString:@"done"], @"SSE completion event should finish");

    output = [NSMutableString string]; terminalKind = nil;
    PCStreamParser *ollama = [[PCStreamParser alloc] initWithKind:@"ollama" text:^(NSString *piece) { [output appendString:piece]; } terminal:^(NSString *kind, NSString *message) { terminalKind = kind; }];
    NSData *first = [@"{\"message\":{\"content\":\"local\"},\"done\":false}\n{\"message\":{\"content\":\" model\"},\"done\":true}\n" dataUsingEncoding:NSUTF8StringEncoding];
    [ollama appendData:[first subdataWithRange:NSMakeRange(0, 17)]];
    [ollama appendData:[first subdataWithRange:NSMakeRange(17, first.length - 17)]];
    [ollama finish];
    PCRequire([output isEqualToString:@"local model"], @"Ollama parser should accumulate NDJSON content");
    PCRequire([terminalKind isEqualToString:@"done"], @"Ollama done record should finish");

    terminalKind = nil;
    PCStreamParser *incomplete = [[PCStreamParser alloc] initWithKind:@"sse" text:^(NSString *piece) {} terminal:^(NSString *kind, NSString *message) { terminalKind = kind; }];
    NSData *deltaOnly = [@"data: {\"type\":\"response.output_text.delta\",\"delta\":\"x\"}\n\n" dataUsingEncoding:NSUTF8StringEncoding];
    [incomplete appendData:deltaOnly]; [incomplete finish];
    PCRequire([terminalKind isEqualToString:@"error"], @"stream without a terminal event should fail");

    puts("transport self-tests passed");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--early-error") == 0) {
            ProviderClient *client=[[ProviderClient alloc] initWithContextRoot:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];__block NSUInteger count=0;
            [client startWithSettings:@{@"provider":@"ollama",@"endpoint":@"http://localhost:11434/api/chat",@"fastModel":@"same",@"thinkModel":@"same",@"ollamaThink":@NO} key:@"" text:@"test" language:@"Python" mode:@"think" image:nil ocr:@"" requestID:@"renderer-native-regression" event:^(NSString *type,NSDictionary *payload){PCRequire([payload[@"id"]isEqual:@"renderer-native-regression"],@"early validation retains caller ID");PCRequire([type isEqual:@"error"],@"same-model Think rejects before transport");NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"type":type,@"payload":payload} options:0 error:nil];puts([[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding].UTF8String);count++;}];PCRequire(count==1,@"early error must emit exactly once synchronously");return 0;
        }
        if (argc == 2 && strcmp(argv[1], "--self-test") == 0) { RunSelfTests(); return 0; }
        if (argc < 2) {
            fprintf(stderr, "Usage: %s --self-test | ENDPOINT [openai|ollama] [cancel]\n", argv[0]);
            return 2;
        }
        NSString *endpoint = [NSString stringWithUTF8String:argv[1]];
        NSString *provider = argc > 2 ? [NSString stringWithUTF8String:argv[2]] : @"openai";
        NSDictionary *settings = @{@"endpoint": endpoint, @"provider": provider,
                                   @"fastModel": @"gpt-5.4-mini", @"thinkModel": @"gpt-5.4-mini",
                                   @"ollamaThink": @YES};
        ProviderClient *client = [[ProviderClient alloc] initWithContextRoot:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        __block BOOL finished = NO;
        [client startWithSettings:settings key:@"mock-test-key" text:@"Given an array of integers, return its length." language:@"Python" mode:(NSProcessInfo.processInfo.environment[@"PC_MODE"] ?: @"fast") image:(getenv("PC_HISTORY") ? @"data:image/jpeg;base64,c3ludGhldGlj" : nil) ocr:(getenv("PC_HISTORY") ? @"DO_NOT_RETAIN_OCR" : @"") event:^(NSString *type, NSDictionary *payload) {
            NSMutableDictionary *line = [NSMutableDictionary dictionaryWithDictionary:payload];
            line[@"type"] = type;
            NSData *json = [NSJSONSerialization dataWithJSONObject:line options:NSJSONWritingFragmentsAllowed error:nil];
            if (json) { fwrite(json.bytes, 1, json.length, stdout); fputc('\n', stdout); fflush(stdout); }
            if ([type isEqualToString:@"done"] || [type isEqualToString:@"error"] || [type isEqualToString:@"canceled"]) finished = YES;
        }];
        const char *cancelAfter = getenv("PC_CANCEL_AFTER");
        if ((cancelAfter && *cancelAfter) || (argc > 3 && strcmp(argv[3], "cancel") == 0)) {
            NSTimeInterval delay = cancelAfter && *cancelAfter ? MAX(0.01, atof(cancelAfter)) : 0.2;
            [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) { [client cancel]; }];
        }
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:190.0];
        while (!finished && [deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        }
        if (!finished) { [client cancel]; fprintf(stderr, "Timed out waiting for transport event.\n"); return 1; }
        if(getenv("PC_HISTORY")){
            finished=NO;[client startWithSettings:settings key:@"mock-test-key" text:@"Follow up on the previous question." language:@"Python" mode:@"fast" image:nil ocr:@"" event:^(NSString *type,NSDictionary *payload){NSMutableDictionary *line=payload.mutableCopy;line[@"type"]=type;NSData *json=[NSJSONSerialization dataWithJSONObject:line options:0 error:nil];puts([[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding].UTF8String);if([@[@"done",@"error",@"canceled"]containsObject:type])finished=YES;}];
            NSDate *end=[NSDate dateWithTimeIntervalSinceNow:8];while(!finished&&end.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];PCRequire(finished,@"history followup must finish");
        }

        return 0;
    }
}
