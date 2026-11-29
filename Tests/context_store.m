#import <Foundation/Foundation.h>
#import "../Sources/ContextStore.h"
#include <sys/stat.h>
static void Require(BOOL value,NSString *message){if(!value){fprintf(stderr,"FAIL %s\n",message.UTF8String);exit(1);}}
static NSString *Sources(NSDictionary *prepared){return [[NSString alloc]initWithData:[NSJSONSerialization dataWithJSONObject:prepared[@"sources"]?:@[] options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding];}
int main(void){@autoreleasepool{
 NSArray *rows=@[
 @[@"What is ProPlane?",@"",@"auto",@"auto",@"proplane"],
 @[@"What is PropLane's pricing?",@"",@"auto",@"auto",@"proplane"],
 @[@"Design ProPlane's notification API",@"",@"auto",@"auto",@"design"],
 @[@"How does ProPlane use array data?",@"",@"auto",@"auto",@"proplane"],
 @[@"What architecture does ProPlane use?",@"",@"auto",@"auto",@"proplane"],
 @[@"Does ProPlane have code for this feature?",@"",@"auto",@"auto",@"proplane"],
 @[@"Implement two sum",@"",@"auto",@"auto",@"coding"],
 @[@"Given an array of integers, return its length.",@"",@"auto",@"auto",@"coding"],
 @[@"Write a function to reverse a linked list",@"",@"auto",@"auto",@"coding"],
 @[@"Design a URL shortener with APIs and storage",@"",@"auto",@"auto",@"design"],
 @[@"AI-assisted coding round: design a backend for a task tracker",@"",@"auto",@"auto",@"design"],
 @[@"Help with the task in this screenshot.",@"LeetCode: Given an array of integers, implement two sum",@"auto",@"auto",@"coding"],
 @[@"",@"System design: build a notification service with API and database",@"auto",@"auto",@"design"],
 @[@"What is ProPlane's roadmap?",@"LeetCode two sum function",@"auto",@"auto",@"proplane"],
 @[@"Why?",@"",@"auto",@"design",@"design"],
 @[@"Can you explain that?",@"",@"auto",@"proplane",@"proplane"],
 @[@"hello",@"",@"auto",@"auto",@"auto"],
 @[@"Help with the task in this screenshot.",@"",@"auto",@"auto",@"auto"],
 @[@"What is ProPlane?",@"",@"coding",@"design",@"coding"],
 @[@"Implement two sum",@"",@"design",@"proplane",@"design"],
 @[@"Design an API",@"",@"proplane",@"coding",@"proplane"],
 @[@"Implement two sum",@"",@"auto",@"proplane",@"coding"],
 @[@"What is ProPlane?",@"",@"auto",@"coding",@"proplane"],
 @[@"Design a payment API",@"",@"auto",@"coding",@"design"]
 ];
 NSUInteger i=0;for(NSArray *row in rows){NSString *actual=[ContextStore routeForText:row[0] ocr:row[1] override:row[2] previous:row[3]];Require([actual isEqual:row[4]],[NSString stringWithFormat:@"routing row %lu expected %@ got %@",(unsigned long)i,row[4],actual]);i++;}
 NSString *root=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 @try {
 ContextStore *store=[[ContextStore alloc]initWithRoot:root];NSError *error=nil;
 Require([store addNote:@"# ProPlane notification overview\nProPlane notifications use a synthetic blue queue and a green retry worker.\n" pack:@"proplane" error:&error]!=nil,@"synthetic note saved");
 NSDictionary *first=[store prepareForText:@"Design ProPlane's notification API" ocr:@"" override:@"auto" previous:@"auto" history:@[] language:@"Python"];
 Require([first[@"task"]isEqual:@"design"]&&[Sources(first) containsString:@"blue queue"],@"mixed task selects design with project grounding");
 Require(![first[@"instructions"]containsString:@"Do not provide brute-force code"],@"design contract not algorithm template");
 NSArray *history=@[@{@"user":@"Design ProPlane's notification API",@"assistant":@"Synthetic previous answer"}];
 NSDictionary *follow=[store prepareForText:@"What about retries?" ocr:@"" override:@"auto" previous:@"design" history:history language:@"Python"];
 Require([follow[@"task"]isEqual:@"design"]&&[Sources(follow) containsString:@"blue queue"],@"short design followup keeps relevant project grounding");
 NSArray *laterHistory=@[@{@"user":@"Why?",@"assistant":@"Synthetic answer",@"project":@YES},@{@"user":@"What about retries?",@"assistant":@"Synthetic answer",@"project":@YES}];
 NSDictionary *later=[store prepareForText:@"Why?" ocr:@"" override:@"auto" previous:@"design" history:laterHistory language:@"Python"];
 Require([later[@"project"]boolValue]&&[Sources(later)containsString:@"blue queue"],@"grounding metadata survives bounded generic followup history");
 // Same-task recognized intent and natural follow-ups retain route, history and evidence.
 for(NSString *question in @[@"Can you explain the API design?",@"How does it scale?",@"Can we add retries?",@"What are the failure modes?",@"What are the tradeoffs?",@"What are the bottlenecks?",@"How would we deploy this?"]){
  NSDictionary *continued=[store prepareForText:question ocr:@"System design: design a URL shortener with APIs and storage" override:@"auto" previous:@"design" history:history language:@"Python"];
  Require([continued[@"task"]isEqual:@"design"]&&[continued[@"project"]boolValue]&&![continued[@"resetHistory"]boolValue]&&[Sources(continued)containsString:@"blue queue"],[NSString stringWithFormat:@"typed continuation ignores incidental OCR: %@",question]);
 }
 NSArray *codingHistory=@[@{@"user":@"Implement two sum for an array",@"assistant":@"Use a synthetic hash map",@"project":@NO}];
 NSDictionary *codingFollow=[store prepareForText:@"Why use a hash map for two sum?" ocr:@"ProPlane notification API" override:@"auto" previous:@"coding" history:codingHistory language:@"Python"];
 Require([codingFollow[@"task"]isEqual:@"coding"]&&![codingFollow[@"resetHistory"]boolValue]&&![codingFollow[@"project"]boolValue],@"recognized coding continuation retains coding history without project evidence");
 for(NSString *delegation in @[@"Help with the task in this screenshot.",@"",@"Explain this"]){
  NSDictionary *screenshot=[store prepareForText:delegation ocr:@"System design: design a URL shortener with APIs and storage" override:@"auto" previous:@"design" history:history language:@"Python"];
  Require([screenshot[@"task"]isEqual:@"design"]&&[screenshot[@"resetHistory"]boolValue]&&![screenshot[@"project"]boolValue]&&![Sources(screenshot)containsString:@"blue queue"],@"delegated screenshot starts fresh same-contract task");
 }
 NSDictionary *unrelated=[store prepareForText:@"Design a URL shortener" ocr:@"" override:@"auto" previous:@"design" history:history language:@"Python"];
 Require([unrelated[@"task"]isEqual:@"design"]&&![Sources(unrelated) containsString:@"blue queue"],@"new same-contract task excludes stale project pack");
 Require([unrelated[@"resetHistory"]boolValue],@"explicit new same-contract task starts fresh history");
 NSDictionary *coding=[store prepareForText:@"Implement two sum" ocr:@"" override:@"auto" previous:@"design" history:history language:@"Python"];
 Require([coding[@"task"]isEqual:@"coding"]&&[coding[@"instructions"]containsString:@"Do not provide brute-force code"]&&![Sources(coding) containsString:@"blue queue"],@"algorithm switch excludes project background and preserves coding contract");
 NSDictionary *prefixedSwitch=[store prepareForText:@"Can you explain two sum?" ocr:@"" override:@"auto" previous:@"design" history:history language:@"Python"];
 Require([prefixedSwitch[@"task"]isEqual:@"coding"]&&[prefixedSwitch[@"resetHistory"]boolValue]&&![Sources(prefixedSwitch) containsString:@"blue queue"],@"followup phrase cannot smuggle stale project grounding across strong intent switch");
 NSDictionary *product=[store prepareForText:@"What architecture does ProPlane use?" ocr:@"LeetCode coding problem" override:@"auto" previous:@"coding" history:@[] language:@"Python"];
 Require([product[@"task"]isEqual:@"proplane"]&&![product[@"instructions"]containsString:@"Do not provide brute-force code"],@"product facts stay product context despite incidental architecture/code cues");
 Require([[store listWithError:&error]count]==1,@"prepared requests do not persist chat or screenshot content");
 } @finally {[[NSFileManager defaultManager]removeItemAtPath:root error:nil];}
 printf("context routing: %lu competing-cue/override/continuity rows and project grounding/reset checks passed\n",(unsigned long)rows.count);
 return 0;
}}
