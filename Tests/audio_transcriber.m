#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import "../Sources/AudioTranscriber.h"
// All inputs are synthetic. No capture, authorization request, Keychain or network.
@interface AudioTranscriber (Testing)
- (double)now;
- (BOOL)current:(NSUInteger)generation;
- (void)fail:(NSString *)message;
- (void)tick;
- (void)sleeping:(id)note;
- (void)ingestResult:(id)result pipe:(id)pipe;
- (void)updateSource;
- (void)stream:(id)stream didStopWithError:(NSError *)error;
- (id)newPipeAtTime:(double)base;
@end
static void Require(BOOL yes,NSString *why){if(!yes){fprintf(stderr,"FAIL: %s\n",why.UTF8String);exit(1);}}
static NSDictionary *Word(NSString *text,double time,double duration){return @{@"text":text,@"start":@(time),@"duration":@(duration)};}
static AVAudioPCMBuffer *PCM(double rate,NSUInteger count,float value){AVAudioFormat *f=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:rate channels:1 interleaved:NO];AVAudioPCMBuffer *b=[[AVAudioPCMBuffer alloc]initWithPCMFormat:f frameCapacity:(AVAudioFrameCount)count];b.frameLength=(AVAudioFrameCount)count;for(NSUInteger i=0;i<count;i++)b.floatChannelData[0][i]=value;return b;}
@interface FakeRequest:NSObject
@property NSUInteger appended;
@property NSUInteger ended;
@end
@implementation FakeRequest
- (void)appendAudioPCMBuffer:(AVAudioPCMBuffer *)buffer {self.appended+=buffer.frameLength;}
- (void)endAudio {self.ended++;}
@end
@interface FakeTask:NSObject
@property SFSpeechRecognitionTaskState state;
@property NSUInteger cancellations;
@end
@implementation FakeTask
- (void)cancel {self.cancellations++;if(self.state!=SFSpeechRecognitionTaskStateCompleted)self.state=SFSpeechRecognitionTaskStateCanceling;}
@end
@interface FakeSegment:NSObject
@property NSString *substring;
@property double timestamp;
@property double duration;
@end
@implementation FakeSegment @end
@interface FakeTranscription:NSObject
@property NSArray *segments;
@property NSString *formattedString;
@end
@implementation FakeTranscription @end
@interface FakeMetadata:NSObject
@property double speechStartTimestamp;
@end
@implementation FakeMetadata @end
@interface FakeResult:NSObject
@property FakeTranscription *bestTranscription;
@property FakeMetadata *speechRecognitionMetadata;
@property(getter=isFinal) BOOL final;
@end
@implementation FakeResult @end
static FakeResult *Result(NSString *text,double time,BOOL final){FakeSegment *s=[FakeSegment new];s.substring=text;s.timestamp=time;s.duration=.4;FakeTranscription *t=[FakeTranscription new];t.segments=@[s];t.formattedString=text;FakeResult *r=[FakeResult new];r.bestTranscription=t;r.final=final;return r;}
@interface FixtureAudio:AudioTranscriber
@property double clock;
@property NSUInteger factories;
@property FakeTask *lastTask;
@end
@implementation FixtureAudio
- (double)now {return self.clock;}
- (id)newPipeAtTime:(double)base {
 Require(!self.lastTask||self.lastTask.state==SFSpeechRecognitionTaskStateCompleted,@"a second recognition never starts while one is active/canceling");self.factories++;
 id pipe=[NSClassFromString(@"ATAudioPipe")new];FakeTask *task=[FakeTask new];task.state=SFSpeechRecognitionTaskStateRunning;FakeRequest *request=[FakeRequest new];[pipe setValuesForKeysWithDictionary:@{@"identifier":[NSString stringWithFormat:@"synthetic-%lu",(unsigned long)self.factories],@"task":task,@"request":request,@"base":@(base),@"started":@(self.clock),@"priorText":@""}];self.lastTask=task;return pipe;
}
@end
int main(void){@autoreleasepool{
 AudioTranscriptBuffer *text=[AudioTranscriptBuffer new];
 [text updateWords:@[Word(@"hello",90,.2),Word(@"incorrect",90.3,.2),Word(@"tail",90.6,.2)] request:@"r" source:@"meeting" final:NO now:91];
 [text updateWords:@[Word(@"hello",90,.2),Word(@"world",90.3,.2)] request:@"r" source:@"meeting" final:NO now:91];
 NSString *snapshot=[text recentForSeconds:30 limit:6000 now:91];Require([snapshot isEqual:@"hello world"],@"shortened partial removes its obsolete tail");
 [text updateWords:@[Word(@"Second",93,.2),Word(@"sentence.",93.3,.2)] request:@"r" source:@"meeting" final:NO now:94];
 Require([[text recentForSeconds:30 limit:6000 now:94]isEqual:@"hello world Second sentence."],@"a disjoint sentence window never deletes the prior sentence");
 [text updateWords:@[Word(@"Second",93,.2),Word(@"sentence!",93.3,.2)] request:@"r" source:@"meeting" final:YES now:94];
 [text updateWords:@[Word(@"stale",93,.2)] request:@"r" source:@"meeting" final:NO now:94];
 Require([[text recentForSeconds:30 limit:6000 now:94]isEqual:@"hello world Second sentence!"],@"final revision replaces partial once and late partial cannot overwrite it");
 [text clear];[text updateWords:@[Word(@"expired",69,.5),Word(@"boundary",69.9,.4),Word(@"recent",99,.5)] request:@"cutoff" source:@"meeting" final:YES now:100];
 Require([[text recentForSeconds:30 limit:6000 now:100]isEqual:@"boundary recent"],@"word timestamps enforce the 30s cutoff including a crossing word");
 Require([[text recentForSeconds:30 limit:6000 now:131]isEqual:@""],@"paused text ages out on wall time without new recognition callbacks");
 [text clear];for(NSUInteger i=0;i<5000;i++)[text updateWords:@[Word(@"bounded",100+i*.001,.01)] request:[NSString stringWithFormat:@"%lu",(unsigned long)i] source:@"meeting" final:YES now:106];Require(text.segments.count<=4000,@"word/range history is bounded");Require([text recentForSeconds:30 limit:20 now:106].length<=20,@"send snapshot character cap");
 AudioPCMMixer *mixer=[AudioPCMMixer new];[mixer addBuffer:PCM(16000,320,.2) source:@"microphone" atTime:100];[mixer addBuffer:PCM(16000,320,.3) source:@"system" atTime:100];AVAudioPCMBuffer *mixed=[mixer frameAtTime:100];Require(mixed.frameLength==320&&fabs(mixed.floatChannelData[0][160]-.5)<.02,@"simultaneous inputs mix into one 20ms frame, not 40ms concatenation");
 AVAudioPCMBuffer *silence=[mixer frameAtTime:100.02];Require(fabs(silence.floatChannelData[0][100])<.0001,@"missing sources contribute silence instead of replaying old audio");
 [mixer clear];[mixer addBuffer:PCM(48000,960,.4) source:@"microphone" atTime:100];AVAudioPCMBuffer *resampled=[mixer frameAtTime:100];Require(resampled.format.sampleRate==16000&&resampled.frameLength==320&&fabs(resampled.floatChannelData[0][160]-.4)<.04,@"48k mic PCM converts to canonical16k before mixing");
 for(NSUInteger i=0;i<400;i++)[mixer addBuffer:PCM(16000,320,.1) source:@"system" atTime:100+i*.02];Require(mixer.queuedSamples<=16000*4+960,@"queued PCM remains bounded during a delayed recognizer");
 __block NSUInteger events=0;FixtureAudio *audio=[[FixtureAudio alloc]initWithEvent:^(NSString *type,NSDictionary *payload){Require(NSThread.isMainThread&&[type isEqual:@"audioStatus"],@"only compact main-thread status is exposed");events++;}];audio.clock=100;
 Require(events==0&&[[audio status][@"state"]isEqual:@"idle"]&&[[audio status][@"source"]isEqual:@"both"],@"passive startup defaults to combined capture without authorization");
 id pipe=[NSClassFromString(@"ATAudioPipe")new];[pipe setValuesForKeysWithDictionary:@{@"identifier":@"sentences",@"base":@90,@"priorText":@""}];
 [audio ingestResult:Result(@"First sentence.",5,NO) pipe:pipe];audio.clock=102;[audio setValue:@102 forKey:@"nextFrame"];FakeResult *window=Result(@"Second sentence.",.5,NO);window.speechRecognitionMetadata=[FakeMetadata new];window.speechRecognitionMetadata.speechStartTimestamp=11;[audio ingestResult:window pipe:pipe];NSString *sentences=[audio recentTranscriptForSeconds:30 limit:6000];Require([sentences containsString:@"First sentence."]&&[sentences containsString:@"Second sentence."],@"speech metadata can identify a later timestamp-reset window without losing earlier speech");NSArray *metadataWords=[[audio valueForKey:@"transcript"]segments];Require(fabs([metadataWords.lastObject[@"start"]doubleValue]-101)<.01,@"metadata rebases reset timestamps onto the capture clock");audio.clock=133;Require([audio recentTranscriptForSeconds:30 limit:6000].length==0,@"reset sentence timestamps still expire normally");
 // Drive production PCM endpointing, not an inferred text-length transition.
 // Both recognitions report timestamp zero: durations and identical wording
 // must not merge because separate utterances own distinct request namespaces.
 for(NSString *second in @[@"Equal sentence.",@"This sentence takes longer.",@"First sentence."]){
  FixtureAudio *utterance=[[FixtureAudio alloc]initWithEvent:nil];utterance.clock=200;[utterance setValue:@"recording" forKey:@"state"];[utterance setValue:@200 forKey:@"nextFrame"];id old=[utterance newPipeAtTime:200];[utterance setValue:old forKey:@"pipe"];AudioPCMMixer *capture=[utterance valueForKey:@"mixer"];
  [capture addBuffer:PCM(16000,3200,.1) source:@"microphone" atTime:200];utterance.clock=200.9;[utterance tick];FakeRequest *oldRequest=[old valueForKey:@"request"];Require(oldRequest.ended==1&&[[old valueForKey:@"retiring"]boolValue],@"half a second of acoustic silence ends a voiced utterance");[utterance ingestResult:Result(@"First sentence.",0,NO) pipe:old];
  utterance.lastTask.state=SFSpeechRecognitionTaskStateCompleted;[capture addBuffer:PCM(16000,3200,.1) source:@"system" atTime:201];utterance.clock=201.9;[utterance tick];id following=[utterance valueForKey:@"pipe"];Require(following!=old&&utterance.factories==2,@"another utterance begins only after the old recognizer completes");FakeResult *nextResult=Result(second,0,NO);if([second containsString:@"longer"])[(FakeSegment *)nextResult.bestTranscription.segments.firstObject setDuration:.8];[utterance ingestResult:nextResult pipe:following];NSString *expected=[NSString stringWithFormat:@"First sentence. %@",second];Require([[utterance recentTranscriptForSeconds:30 limit:6000]isEqual:expected],@"equal, longer and identical reset utterances all retain the previous sentence");
  FakeResult *correction=Result(@"Corrected second sentence.",0,NO);[utterance ingestResult:correction pipe:following];Require([[utterance recentTranscriptForSeconds:30 limit:6000]isEqual:@"First sentence. Corrected second sentence."],@"partial revisions stay inside the current utterance and do not append duplicates");utterance.lastTask.state=SFSpeechRecognitionTaskStateCompleted;[utterance stop];[utterance shutdown];
 }
 audio.clock=200;[audio setValue:@"requesting" forKey:@"state"];[audio setValue:@7 forKey:@"generation"];Require([audio current:7],@"current permission generation");[audio stop];Require(![audio current:7]&&[[audio status][@"state"]isEqual:@"idle"],@"pause invalidates permission callbacks immediately without capture");
 [audio setValue:@"recording" forKey:@"state"];[audio setValue:@YES forKey:@"micActive"];[audio setValue:@NO forKey:@"systemActive"];[audio updateSource];Require([[audio status][@"source"]isEqual:@"microphone"]&&[[audio status][@"message"]containsString:@"Mac audio unavailable"],@"actual microphone fallback is disclosed");[audio setValue:@NO forKey:@"micActive"];[audio setValue:@YES forKey:@"systemActive"];[audio updateSource];Require([[audio status][@"source"]isEqual:@"system"],@"actual system-only fallback is disclosed");[audio setValue:@NO forKey:@"systemActive"];
 id active=[NSClassFromString(@"ATAudioPipe")new];FakeTask *task=[FakeTask new];task.state=SFSpeechRecognitionTaskStateRunning;FakeRequest *request=[FakeRequest new];[active setValuesForKeysWithDictionary:@{@"identifier":@"old",@"task":task,@"request":request,@"base":@150,@"started":@150,@"priorText":@""}];[audio setValue:active forKey:@"pipe"];audio.lastTask=task;[audio setValue:@200 forKey:@"nextFrame"];[audio tick];Require(request.ended==1&&audio.factories==0,@"renewal ends the old request before creating any replacement");audio.clock=202;[audio tick];Require(task.cancellations>0&&audio.factories==0,@"cancellation in progress never overlaps another task");task.state=SFSpeechRecognitionTaskStateCompleted;[audio tick];Require(audio.factories==1,@"replacement starts only after completion");FakeRequest *next=[audio valueForKeyPath:@"pipe.request"];Require(next.appended>0,@"mixed frames captured during serial renewal are retained and delivered");
 audio.lastTask.state=SFSpeechRecognitionTaskStateCompleted;[audio sleeping:nil];Require([audio recentTranscriptForSeconds:30 limit:6000].length==0&&[[audio status][@"state"]isEqual:@"idle"],@"sleep clears old speech even when the host clock does not advance");[audio shutdown];[audio startWithSource:@"both" locale:@"en-US"];Require(![audio current:8],@"shutdown never restarts capture");
 puts("audio: canonical timed mixing/resampling, bounded PCM, sentence/partial/final preservation, strict30s expiry, serial recognition renewal and passive lifecycle passed; no live audio");
}return 0;}
