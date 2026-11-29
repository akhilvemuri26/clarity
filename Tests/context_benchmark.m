// Synthetic local preparation benchmark. No real packs, providers, or network.
#import <Foundation/Foundation.h>
#import "../Sources/ContextStore.h"
#import <sys/stat.h>
#import <mach/mach_time.h>
#import <math.h>

static void Require(BOOL condition, NSString *message) {
    if (!condition) @throw [NSException exceptionWithName:@"BenchmarkFixture" reason:message userInfo:nil];
}
static double Milliseconds(uint64_t start, uint64_t end) {
    static mach_timebase_info_data_t scale;
    if (!scale.denom) mach_timebase_info(&scale);
    return (double)(end-start) * (double)scale.numer / (double)scale.denom / 1000000.0;
}
static double Percentile(NSArray<NSNumber *> *samples, double percentile) {
    NSArray<NSNumber *> *sorted=[samples sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger index=(NSUInteger)ceil(percentile*(double)sorted.count)-1;
    return sorted[MIN(index,sorted.count-1)].doubleValue;
}
static NSDictionary *Measure(ContextStore *store, NSMutableArray<NSNumber *> *samples) {
    uint64_t start=mach_absolute_time();
    NSDictionary *prepared=[store prepareForText:@"What does ProPlane benchmark fixture document 7 say about dispatch routing?" ocr:@"" override:@"auto" previous:@"auto" history:@[] language:@"Python"];
    uint64_t end=mach_absolute_time();
    [samples addObject:@(Milliseconds(start,end))];
    Require([prepared[@"task"] isEqual:@"proplane"] && [prepared[@"sources"] count]>0, @"Synthetic preparation must route to project context and supply evidence.");
    return prepared;
}
static NSDictionary *Supplied(NSDictionary *prepared) {
    NSArray *sources=prepared[@"sources"];
    NSUInteger characters=0, bytes=0;
    for (NSDictionary *source in sources) {
        NSString *text=source[@"text"];
        Require([text isKindOfClass:NSString.class], @"Prepared excerpt is missing text.");
        characters+=text.length;
        bytes+=[text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    }
    NSData *serialized=[NSJSONSerialization dataWithJSONObject:sources?:@[] options:0 error:nil];
    return @{@"chunks":@(sources.count), @"distinct_source_names":@([prepared[@"sourceNames"]count]), @"text_characters":@(characters), @"text_utf8_bytes":@(bytes), @"serialized_source_utf8_bytes":@(serialized.length)};
}
int main(int argc, const char *argv[]) { @autoreleasepool {
    if (argc!=1) { fputs("Usage: context-benchmark-tests (no flags; 20 cold and 20 warm samples)\n",stderr); return 2; }
    NSString *fixture=[NSTemporaryDirectory() stringByAppendingPathComponent:[@"clarity-context-benchmark-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *input=[fixture stringByAppendingPathComponent:@"inputs"];
    NSString *root=[fixture stringByAppendingPathComponent:@"contexts"];
    int result=0;
    @try {
        NSError *error=nil;
        Require([NSFileManager.defaultManager createDirectoryAtPath:input withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error], @"Could not create synthetic input directory.");
        chmod(fixture.fileSystemRepresentation,0700);chmod(input.fileSystemRepresentation,0700);
        Require([NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:&error], @"Could not create synthetic context root.");
        chmod(root.fileSystemRepresentation,0700);
        ContextStore *importer=[[ContextStore alloc]initWithRoot:root];
        NSUInteger packBytes=0;
        for(NSUInteger i=0;i<16;i++) {
            NSMutableString *content=[NSMutableString stringWithFormat:@"# ProPlane synthetic benchmark document %lu\n\n",(unsigned long)i];
            NSString *line=[NSString stringWithFormat:@"Synthetic ProPlane benchmark fixture document %lu describes dispatch routing through a blue queue and a green worker. All details are artificial benchmark evidence.\n",(unsigned long)i];
            while(content.length+line.length<=131072) [content appendString:line];
            // ASCII padding completes the exact approved per-file size without long lines.
            NSUInteger remaining=131072-content.length;
            if(remaining) {
                NSString *tail=[@"synthetic fixture padding " stringByPaddingToLength:remaining withString:@"x" startingAtIndex:0];
                [content appendString:tail];
            }
            NSData *data=[content dataUsingEncoding:NSUTF8StringEncoding];
            Require(data.length==131072,@"Synthetic document must be exactly 128 KiB.");
            for(NSString *part in [content componentsSeparatedByString:@"\n"]) Require(part.length<=256,@"Synthetic line exceeded 256 characters.");
            NSString *path=[input stringByAppendingPathComponent:[NSString stringWithFormat:@"benchmark-%02lu.md",(unsigned long)i]];
            Require([data writeToFile:path options:NSDataWritingAtomic error:&error],@"Could not write synthetic input file.");
            chmod(path.fileSystemRepresentation,0600);
            Require([importer importFile:path pack:@"proplane" error:&error]!=nil,error.localizedDescription?:@"Could not import synthetic document.");
            packBytes+=data.length;
        }
        NSArray *inventory=[importer listWithError:&error];
        Require(inventory.count==16,@"The benchmark pack must contain sixteen documents.");
        Require(packBytes==2097152,@"The benchmark pack must contain exactly two MiB of source text.");
        NSMutableArray<NSNumber *> *cold=[NSMutableArray new],*warm=[NSMutableArray new];
        NSDictionary *coldPrepared=nil,*warmPrepared=nil;
        for(NSUInteger i=0;i<20;i++) { @autoreleasepool {
            ContextStore *store=[[ContextStore alloc]initWithRoot:root];
            coldPrepared=Measure(store,cold);
        } }
        ContextStore *warmStore=[[ContextStore alloc]initWithRoot:root];
        NSMutableArray *warmup=[NSMutableArray new];Measure(warmStore,warmup);
        for(NSUInteger i=0;i<20;i++) { @autoreleasepool { warmPrepared=Measure(warmStore,warm); } }
        NSDictionary *metrics=@{
            @"schema":@"clarity.context-preparation-benchmark.v1",
            @"fixture":@{@"pack":@"proplane",@"documents":@(inventory.count),@"pack_source_utf8_bytes":@(packBytes),@"per_document_utf8_bytes":@131072,@"maximum_line_characters":@256},
            @"cold":@{@"samples":@(cold.count),@"p50_ms":@(Percentile(cold,.50)),@"p95_ms":@(Percentile(cold,.95)),@"cache_scope":@"Fresh ContextStore parsed cache; operating-system filesystem cache was not purged",@"supplied":Supplied(coldPrepared)},
            @"warm":@{@"samples":@(warm.count),@"p50_ms":@(Percentile(warm,.50)),@"p95_ms":@(Percentile(warm,.95)),@"cache_scope":@"Same ContextStore after one untimed warmup",@"supplied":Supplied(warmPrepared)}
        };
        NSData *output=[NSJSONSerialization dataWithJSONObject:metrics options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:&error];
        Require(output!=nil,@"Could not serialize benchmark metrics.");
        fwrite(output.bytes,1,output.length,stdout);fputc('\n',stdout);
    } @catch(NSException *exception) {
        // Only fixture/validation diagnostics; never emit source content or paths.
        fputs("Synthetic context benchmark setup or measurement failed.\n",stderr);result=1;
    } @finally {
        [NSFileManager.defaultManager removeItemAtPath:fixture error:nil];
    }
    return result;
} }
