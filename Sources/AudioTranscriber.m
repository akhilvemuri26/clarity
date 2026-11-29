#import "AudioTranscriber.h"
#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <CoreMedia/CoreMedia.h>
#include <mach/mach_time.h>
#include <float.h>
#include <string.h>
#include <math.h>

static double ATNow(void) { return [AVAudioTime secondsForHostTime:mach_absolute_time()]; }
static const double ATRate=16000,ATFrameSeconds=.02,ATWindow=30;
static const NSUInteger ATFrameSamples=320,ATMaxCharacters=60000;
static AVAudioFormat *ATFormat(void) {return [[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:ATRate channels:1 interleaved:NO];}

@implementation AudioTranscriptBuffer { NSMutableArray<NSMutableDictionary *> *_words; NSMutableDictionary *_ranges; }
- (instancetype)init {if((self=[super init])){_words=[NSMutableArray array];_ranges=[NSMutableDictionary dictionary];}return self;}
- (void)updateWords:(NSArray<NSDictionary *> *)words request:(NSString *)request source:(NSString *)source final:(BOOL)final now:(double)now {
 if(!words.count){[self pruneAtTime:now];return;}
 double first=DBL_MAX,last=-DBL_MAX;
 for(NSDictionary *word in words){double start=[word[@"start"]doubleValue],duration=MAX(.01,[word[@"duration"]doubleValue]);if(isfinite(start)&&isfinite(duration)){first=MIN(first,start);last=MAX(last,start+duration);}}
 if(first==DBL_MAX)return;
 // A cumulative partial revises its own time range. Disjoint prior sentences stay.
 NSDictionary *prior=_ranges[request];double priorFirst=[prior[@"first"]doubleValue],priorLast=[prior[@"last"]doubleValue];BOOL revising=prior&&first<priorLast+.05&&last>priorFirst-.05;
 double removeFirst=revising?MIN(first,priorFirst):first,removeLast=revising?MAX(last,priorLast):last;
 NSIndexSet *replace=[_words indexesOfObjectsPassingTest:^BOOL(NSDictionary *w,NSUInteger i,BOOL *stop){return [w[@"request"]isEqual:request]&&(final||![w[@"final"]boolValue])&&[w[@"start"]doubleValue]>=removeFirst-.05&&[w[@"start"]doubleValue]<removeLast;}];
 [_words removeObjectsAtIndexes:replace];_ranges[request]=@{@"first":@(first),@"last":@(last)};
 for(NSDictionary *input in words){NSString *text=[input[@"text"]isKindOfClass:NSString.class]?input[@"text"]:@"";text=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];double start=[input[@"start"]doubleValue],duration=MAX(.01,[input[@"duration"]doubleValue]);
  if(!text.length||!isfinite(start)||!isfinite(duration)||start+duration<=now-ATWindow||start>now+.25)continue;
  BOOL duplicate=NO;for(NSDictionary *old in _words)if([old[@"request"]isEqual:request]&&fabs([old[@"start"]doubleValue]-start)<.05){duplicate=YES;break;}if(duplicate)continue;
  if(text.length>1024)text=[text substringToIndex:1024];
  [_words addObject:[@{@"request":request,@"source":source,@"text":text,@"start":@(start),@"duration":@(duration),@"final":final?@YES:@NO,@"unfinished":@NO}mutableCopy]];
 }
 [_words sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[@"start"]compare:b[@"start"]];}];[self pruneAtTime:now];
}
- (void)pruneAtTime:(double)now {
 NSIndexSet *expired=[_words indexesOfObjectsPassingTest:^BOOL(NSDictionary *w,NSUInteger i,BOOL *stop){return [w[@"start"]doubleValue]+[w[@"duration"]doubleValue]<=now-ATWindow;}];[_words removeObjectsAtIndexes:expired];
 for(NSString *key in [_ranges.allKeys copy])if([_ranges[key][@"last"]doubleValue]<=now-ATWindow)[_ranges removeObjectForKey:key];
 NSUInteger chars=0;for(NSDictionary *w in _words)chars+=[w[@"text"]length];while(_words.count>4000||chars>ATMaxCharacters){chars-=[_words.firstObject[@"text"]length];[_words removeObjectAtIndex:0];}
 if(_ranges.count>_words.count+4){NSMutableSet *present=[NSMutableSet set];for(NSDictionary *w in _words)[present addObject:w[@"request"]];for(NSString *key in [_ranges.allKeys copy])if(![present containsObject:key])[_ranges removeObjectForKey:key];}
}
- (NSString *)recentForSeconds:(double)seconds limit:(NSUInteger)limit now:(double)now {
 [self pruneAtTime:now];if(!limit||seconds<=0)return @"";double cutoff=now-MIN(ATWindow,seconds);NSMutableArray *text=[NSMutableArray array];
 for(NSDictionary *w in _words)if([w[@"start"]doubleValue]+[w[@"duration"]doubleValue]>cutoff&&[w[@"start"]doubleValue]<=now)[text addObject:w[@"text"]];
 NSString *result=[text componentsJoinedByString:@" "];while(result.length>MIN(limit,ATMaxCharacters)&&text.count){[text removeObjectAtIndex:0];result=[text componentsJoinedByString:@" "];}return result;
}
- (NSArray *)segments {NSMutableArray *copy=[NSMutableArray array];for(NSDictionary *w in _words)[copy addObject:[w copy]];return [copy copy];}
- (void)finishPending {for(NSMutableDictionary *w in _words)if(![w[@"final"]boolValue])w[@"unfinished"]=@YES;}
- (void)clear {[_words removeAllObjects];[_ranges removeAllObjects];}
@end

// Main-thread bounded capture queues. Each source is resampled independently;
// equal wall-clock ranges are SUMMED, not serialized into twice the audio time.
@implementation AudioPCMMixer {
 NSMutableDictionary<NSString *,NSMutableArray<NSDictionary *> *> *_chunks;
 NSMutableDictionary<NSString *,AVAudioConverter *> *_converters;
}
- (instancetype)init {if((self=[super init])){_chunks=[NSMutableDictionary dictionary];_converters=[NSMutableDictionary dictionary];}return self;}
- (void)addBuffer:(AVAudioPCMBuffer *)buffer source:(NSString *)source atTime:(double)time {
 if(!buffer.frameLength||!isfinite(time)||buffer.frameLength>buffer.format.sampleRate*2)return;
 AVAudioConverter *converter=_converters[source];if(!converter||![converter.inputFormat isEqual:buffer.format]){converter=[[AVAudioConverter alloc]initFromFormat:buffer.format toFormat:ATFormat()];converter.downmix=YES;converter.primeMethod=AVAudioConverterPrimeMethod_None;if(!converter)return;_converters[source]=converter;}
 AVAudioFrameCount capacity=(AVAudioFrameCount)ceil(buffer.frameLength*ATRate/buffer.format.sampleRate)+64;
 AVAudioPCMBuffer *output=[[AVAudioPCMBuffer alloc]initWithPCMFormat:ATFormat() frameCapacity:capacity];__block BOOL supplied=NO;NSError *error=nil;
 [converter convertToBuffer:output error:&error withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount packets,AVAudioConverterInputStatus *status){if(supplied){*status=AVAudioConverterInputStatus_NoDataNow;return nil;}supplied=YES;*status=AVAudioConverterInputStatus_HaveData;return buffer;}];
 if(error||!output.frameLength||!output.floatChannelData)return;
 NSMutableArray *queue=_chunks[source];if(!queue){queue=[NSMutableArray array];_chunks[source]=queue;}
 [queue addObject:@{@"start":@(time),@"buffer":output}];
 while(queue.count>250 || (queue.count&&time-[queue.firstObject[@"start"]doubleValue]>4))[queue removeObjectAtIndex:0];
}
- (AVAudioPCMBuffer *)frameAtTime:(double)time {
 AVAudioPCMBuffer *result=[[AVAudioPCMBuffer alloc]initWithPCMFormat:ATFormat() frameCapacity:(AVAudioFrameCount)ATFrameSamples];result.frameLength=(AVAudioFrameCount)ATFrameSamples;float *samples=result.floatChannelData[0];memset(samples,0,ATFrameSamples*sizeof(float));
 for(NSMutableArray *queue in _chunks.allValues){
  while(queue.count){NSDictionary *chunk=queue.firstObject;AVAudioPCMBuffer *buffer=chunk[@"buffer"];if([chunk[@"start"]doubleValue]+buffer.frameLength/ATRate<=time)[queue removeObjectAtIndex:0];else break;}
  for(NSDictionary *chunk in queue){double start=[chunk[@"start"]doubleValue];AVAudioPCMBuffer *buffer=chunk[@"buffer"];if(start>=time+ATFrameSeconds)break;NSInteger offset=(NSInteger)llround((start-time)*ATRate);float *input=buffer.floatChannelData[0];
   for(NSUInteger i=0;i<buffer.frameLength;i++){NSInteger target=offset+(NSInteger)i;if(target>=0&&target<(NSInteger)ATFrameSamples)samples[target]+=input[i];}
  }
 }
 // Preserve headroom when both devices hear the same voice; never emit NaN/Inf.
 for(NSUInteger i=0;i<ATFrameSamples;i++)samples[i]=isfinite(samples[i])?fmaxf(-1,fminf(1,samples[i])):0;
 return result;
}
- (NSUInteger)queuedSamples {NSUInteger count=0;for(NSArray *queue in _chunks.allValues)for(NSDictionary *chunk in queue)count+=[(AVAudioPCMBuffer *)chunk[@"buffer"]frameLength];return count;}
- (void)clear {[_chunks removeAllObjects];[_converters removeAllObjects];}
@end

@interface ATAudioPipe:NSObject
@property NSString *identifier;
@property SFSpeechRecognizer *recognizer;
@property SFSpeechAudioBufferRecognitionRequest *request;
@property SFSpeechRecognitionTask *task;
@property double base;
@property double started;
@property double offset;
@property double priorEnd;
@property double priorReceived;
@property NSString *priorText;
@property double firstVoiceStart;
@property double lastVoiceEnd;
@property double voicedDuration;
@property NSUInteger window;
@property BOOL retiring;
@property BOOL finished;
@end
@implementation ATAudioPipe @end

@interface AudioTranscriber () <SCStreamOutput,SCStreamDelegate>
@end
@implementation AudioTranscriber {
 AudioTranscriberEvent _event;
 AudioTranscriptBuffer *_transcript;
 AudioPCMMixer *_mixer;
 NSString *_state,*_source,*_requestedSource,*_locale,*_message;
 NSUInteger _generation;
 BOOL _closed,_micAllowed,_micActive,_systemActive,_systemStarting,_tapInstalled;
 double _started,_elapsed,_nextFrame,_renewStarted,_lastPublished,_stopStarted;
 ATAudioPipe *_pipe;
 NSMutableArray<NSDictionary *> *_pendingFrames;
 SCStream *_stream;
 AVAudioEngine *_engine;
 NSTimer *_timer;
 dispatch_semaphore_t _pendingBuffers;
}
- (instancetype)initWithEvent:(AudioTranscriberEvent)event {
 if((self=[super init])){_event=[event copy];_transcript=[AudioTranscriptBuffer new];_mixer=[AudioPCMMixer new];_pendingFrames=[NSMutableArray array];_state=@"idle";_source=@"both";_requestedSource=@"both";_locale=@"en-US";_message=@"Paused · last 30 seconds accompany Send";_pendingBuffers=dispatch_semaphore_create(8);
 [[NSWorkspace sharedWorkspace].notificationCenter addObserver:self selector:@selector(sleeping:) name:NSWorkspaceWillSleepNotification object:nil];}return self;
}
- (void)pauseForSleep {[self stop];++_generation;[_transcript clear];_state=@"idle";_message=@"Paused after sleep · recent audio cleared";[self publish];}
- (void)sleeping:(NSNotification *)note {if(NSThread.isMainThread)[self pauseForSleep];else dispatch_async(dispatch_get_main_queue(),^{[self pauseForSleep];});}
- (double)now {return ATNow();}
- (NSString *)recentTranscriptForSeconds:(NSTimeInterval)seconds limit:(NSUInteger)limit {return [_transcript recentForSeconds:seconds limit:limit now:[self now]];}
- (NSString *)transcriptSnapshotWithLimit:(NSUInteger)limit {return [self recentTranscriptForSeconds:ATWindow limit:limit];}
- (NSDictionary *)status {double elapsed=[_state isEqual:@"recording"]?[self now]-_started:_elapsed;return @{@"state":_state,@"source":_source,@"requestedSource":_requestedSource,@"locale":_locale,@"elapsed":@(MAX(0,elapsed)),@"localOnly":@YES,@"recentCharacters":@([self recentTranscriptForSeconds:ATWindow limit:ATMaxCharacters].length),@"message":_message?:@""};}
- (void)publish {if(_event)_event(@"audioStatus",[self status]);}
- (BOOL)current:(NSUInteger)generation {return !_closed&&generation==_generation&&([_state isEqual:@"requesting"]||[_state isEqual:@"recording"]);}
- (void)updateSource {
 _source=_micActive&&_systemActive?@"both":_micActive?@"microphone":_systemActive?@"system":_requestedSource;
 if([_state isEqual:@"recording"]){_message=[_source isEqual:@"both"]?@"Mic + Mac audio · last 30 seconds accompany Send":[_source isEqual:@"microphone"]?@"Mic only · Mac audio unavailable · last 30 seconds accompany Send":@"Mac audio only · mic unavailable · last 30 seconds accompany Send";}
 [self publish];
}
- (void)startWithSource:(NSString *)source locale:(NSString *)locale {
 NSAssert(NSThread.isMainThread,@"AudioTranscriber is main-thread confined");if(_closed||!([_state isEqual:@"idle"]||[_state isEqual:@"error"]))return;
 if(_pipe&&_pipe.task.state!=SFSpeechRecognitionTaskStateCompleted){_message=@"The previous recognition task is still finishing. Try play again in a moment.";[self publish];return;}_pipe=nil;
 if(![@[@"system",@"microphone",@"both"]containsObject:source]){[self fail:@"Choose system, microphone, or both."];return;}
 _requestedSource=[source copy];_source=[source copy];_locale=locale.length?[locale copy]:@"en-US";_state=@"requesting";_message=@"Starting on-device audio…";_micAllowed=NO;_elapsed=0;NSUInteger generation=++_generation;[self publish];
 SFSpeechRecognizer *recognizer=[[SFSpeechRecognizer alloc]initWithLocale:[[NSLocale alloc]initWithLocaleIdentifier:_locale]];if(!recognizer||!recognizer.supportsOnDeviceRecognition||!recognizer.isAvailable){[self fail:@"On-device speech recognition is unavailable for this language. No cloud fallback is used."];return;}
 __weak typeof(self) weak=self;[SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status){dispatch_async(dispatch_get_main_queue(),^{typeof(self) self=weak;if(![self current:generation])return;if(status!=SFSpeechRecognizerAuthorizationStatusAuthorized){[self fail:@"Enable Clarity in Privacy & Security → Speech Recognition."];return;}[self requestMicrophone:generation];});}];
}
- (void)requestMicrophone:(NSUInteger)generation {
 if([_requestedSource isEqual:@"system"]){[self prepareCapture:generation];return;}
 __weak typeof(self) weak=self;[AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL allowed){dispatch_async(dispatch_get_main_queue(),^{typeof(self) self=weak;if(![self current:generation])return;self->_micAllowed=allowed;if(!allowed&&[self->_requestedSource isEqual:@"microphone"]){[self fail:@"Enable Clarity in Privacy & Security → Microphone."];return;}[self prepareCapture:generation];});}];
}
- (void)prepareCapture:(NSUInteger)generation {
 if(![self current:generation])return;if([_requestedSource isEqual:@"microphone"]){[self beginCapture:nil generation:generation];return;}
 __weak typeof(self) weak=self;[SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content,NSError *error){dispatch_async(dispatch_get_main_queue(),^{typeof(self) self=weak;if(![self current:generation])return;if(error||!content.displays.count){if(self->_micAllowed)[self beginCapture:nil generation:generation];else[self fail:@"No audio source is available. Enable Microphone and Screen & System Audio Recording for Clarity."];return;}[self beginCapture:content generation:generation];});}];
}
- (ATAudioPipe *)newPipeAtTime:(double)base {
 // Never create another task until the previous task has actually completed.
 NSAssert(!_pipe||_pipe.task.state==SFSpeechRecognitionTaskStateCompleted,@"Recognition tasks must not overlap");
 ATAudioPipe *pipe=[ATAudioPipe new];pipe.identifier=NSUUID.UUID.UUIDString;pipe.base=base;pipe.started=[self now];pipe.priorText=@"";pipe.recognizer=[[SFSpeechRecognizer alloc]initWithLocale:[[NSLocale alloc]initWithLocaleIdentifier:_locale]];
 if(!pipe.recognizer.isAvailable||!pipe.recognizer.supportsOnDeviceRecognition)return nil;
 pipe.request=[SFSpeechAudioBufferRecognitionRequest new];pipe.request.requiresOnDeviceRecognition=YES;pipe.request.shouldReportPartialResults=YES;pipe.request.addsPunctuation=YES;pipe.request.taskHint=SFSpeechRecognitionTaskHintDictation;
 NSUInteger generation=_generation;__weak typeof(self) weak=self;__weak ATAudioPipe *weakPipe=pipe;
 pipe.task=[pipe.recognizer recognitionTaskWithRequest:pipe.request resultHandler:^(SFSpeechRecognitionResult *result,NSError *error){dispatch_async(dispatch_get_main_queue(),^{typeof(self) self=weak;ATAudioPipe *p=weakPipe;if(!self||!p||generation!=self->_generation||p!=self->_pipe)return;
  if(result)[self ingestResult:result pipe:p];
  if(result.isFinal||error){p.finished=YES;if([self->_state isEqual:@"recording"]){if(error&&!p.retiring&&error.code!=1110){[self fail:[NSString stringWithFormat:@"On-device transcription stopped: %@",error.localizedDescription]];return;}[self retireCurrentPipe];}}
 });}];return pipe;
}
- (void)ingestResult:(SFSpeechRecognitionResult *)result pipe:(ATAudioPipe *)pipe {
 NSArray<SFTranscriptionSegment *> *segments=result.bestTranscription.segments;if(!segments.count)return;double now=[self now];SFTranscriptionSegment *first=segments.firstObject,*last=segments.lastObject;double rawEnd=last.timestamp+last.duration;NSString *text=result.bestTranscription.formattedString;
 // PCM endpointing gives successive utterances separate request IDs even when
 // Apple repeats identical text or restarts segment timestamps at zero. Do not
 // guess a new utterance from text length: a shorter result may be a correction.
 if(!pipe.priorText.length&&pipe.voicedDuration>0&&first.timestamp<.15&&pipe.firstVoiceStart-pipe.base>.25)pipe.offset=pipe.firstVoiceStart-pipe.base-first.timestamp;
 SFSpeechRecognitionMetadata *metadata=result.speechRecognitionMetadata;
 double speechStart=metadata?metadata.speechStartTimestamp:NAN;
 if(isfinite(speechStart)&&speechStart>=0){
  if(pipe.priorText.length&&speechStart>pipe.offset+pipe.priorEnd+.1){pipe.window++;pipe.offset=MAX(0,speechStart-first.timestamp);}
  else if(!pipe.priorText.length)pipe.offset=MAX(pipe.offset,MAX(0,speechStart-first.timestamp));
 }
 NSMutableArray *words=[NSMutableArray array];for(SFTranscriptionSegment *segment in segments)[words addObject:@{@"text":segment.substring,@"start":@(pipe.base+pipe.offset+segment.timestamp),@"duration":@(segment.duration)}];
 NSString *window=pipe.window?[pipe.identifier stringByAppendingFormat:@"/%lu",(unsigned long)pipe.window]:pipe.identifier;
 [_transcript updateWords:words request:window source:@"meeting" final:result.isFinal now:now];pipe.priorEnd=rawEnd;pipe.priorText=text;pipe.priorReceived=now;[self publish];
}
- (void)appendMixedFrame:(NSDictionary *)frame pipe:(ATAudioPipe *)pipe {
 AVAudioPCMBuffer *buffer=frame[@"buffer"];double start=[frame[@"time"]doubleValue],duration=buffer.frameLength/ATRate;
 [pipe.request appendAudioPCMBuffer:buffer];
 float *samples=buffer.floatChannelData[0];double energy=0;float peak=0;
 for(NSUInteger i=0;i<buffer.frameLength;i++){float value=samples[i];energy+=value*value;peak=fmaxf(peak,fabsf(value));}
 BOOL voice=buffer.frameLength&&sqrt(energy/buffer.frameLength)>=.006&&peak>=.018;
 if(voice){if(pipe.voicedDuration==0)pipe.firstVoiceStart=start;pipe.voicedDuration+=duration;pipe.lastVoiceEnd=start+duration;}
 // End at an actual acoustic boundary, not at an ASR string replacement.
 // Following PCM stays queued while this request drains and completes.
 else if(pipe.voicedDuration>=.12&&start+duration-pipe.lastVoiceEnd>=.5)[self retireCurrentPipe];
}
- (void)retireCurrentPipe {
 if(!_pipe||_pipe.retiring)return;_pipe.retiring=YES;_renewStarted=[self now];[_pipe.request endAudio];
}
- (void)acceptBuffer:(AVAudioPCMBuffer *)buffer source:(NSString *)source time:(double)time generation:(NSUInteger)generation {
 if(![self current:generation]||![_state isEqual:@"recording"])return;
 // Device clocks use host time. Reject nonsensical timestamps rather than fill huge gaps.
 if(!isfinite(time)||fabs(time-[self now])>5)time=[self now]-buffer.frameLength/buffer.format.sampleRate;
 [_mixer addBuffer:buffer source:source atTime:time];
}
- (BOOL)startMicrophone:(NSUInteger)generation {
 if(!_micAllowed)return NO;NSError *error=nil;
 @try {_engine=[AVAudioEngine new];AVAudioInputNode *input=_engine.inputNode;AVAudioFormat *format=[input outputFormatForBus:0];if(format.sampleRate<=0||!format.channelCount){_engine=nil;return NO;}
  __weak typeof(self) weak=self;[input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer,AVAudioTime *when){typeof(self) self=weak;if(!self||dispatch_semaphore_wait(self->_pendingBuffers,DISPATCH_TIME_NOW))return;
   AVAudioPCMBuffer *copy=[[AVAudioPCMBuffer alloc]initWithPCMFormat:buffer.format frameCapacity:buffer.frameLength];copy.frameLength=buffer.frameLength;const AudioBufferList *src=buffer.audioBufferList;AudioBufferList *dst=copy.mutableAudioBufferList;
   for(UInt32 i=0;i<src->mNumberBuffers;i++)memcpy(dst->mBuffers[i].mData,src->mBuffers[i].mData,MIN(dst->mBuffers[i].mDataByteSize,src->mBuffers[i].mDataByteSize));
   double time=when.isHostTimeValid?[AVAudioTime secondsForHostTime:when.hostTime]:ATNow()-buffer.frameLength/buffer.format.sampleRate;
   dispatch_async(dispatch_get_main_queue(),^{[self acceptBuffer:copy source:@"microphone" time:time generation:generation];dispatch_semaphore_signal(self->_pendingBuffers);});}];_tapInstalled=YES;
  if(![_engine startAndReturnError:&error]){[self releaseMicrophone];return NO;}return YES;
 }@catch(NSException *exception){[self releaseMicrophone];return NO;}
}
- (void)beginCapture:(SCShareableContent *)content generation:(NSUInteger)generation {
 if(![self current:generation])return;_started=[self now];_nextFrame=_started;[_mixer clear];[_pendingFrames removeAllObjects];_micActive=[self startMicrophone:generation];_systemActive=NO;_systemStarting=NO;
 if(content){NSMutableArray *excluded=[NSMutableArray array];for(SCRunningApplication *app in content.applications)if(app.processID==NSProcessInfo.processInfo.processIdentifier)[excluded addObject:app];SCContentFilter *filter=[[SCContentFilter alloc]initWithDisplay:content.displays.firstObject excludingApplications:excluded exceptingWindows:@[]];SCStreamConfiguration *config=[SCStreamConfiguration new];config.width=2;config.height=2;config.minimumFrameInterval=CMTimeMake(1,1);config.queueDepth=3;config.capturesAudio=YES;config.excludesCurrentProcessAudio=YES;config.sampleRate=16000;config.channelCount=1;
  _stream=[[SCStream alloc]initWithFilter:filter configuration:config delegate:self];NSError *error=nil;if(![_stream addStreamOutput:self type:SCStreamOutputTypeAudio sampleHandlerQueue:dispatch_get_main_queue() error:&error])_stream=nil;
 }
 if(!_micActive&&!_stream){[self fail:@"No requested audio source could start. Check microphone and Mac audio permissions/devices."];return;}
 _state=@"recording";_pipe=[self newPipeAtTime:_nextFrame];if(!_pipe){[self fail:@"On-device recognition became unavailable."];return;}
 if(_stream){_systemStarting=YES;SCStream *stream=_stream;__weak typeof(self) weak=self;[stream startCaptureWithCompletionHandler:^(NSError *error){dispatch_async(dispatch_get_main_queue(),^{typeof(self) self=weak;if(![self current:generation]){[stream stopCaptureWithCompletionHandler:nil];return;}self->_systemStarting=NO;if(error){self->_stream=nil;[stream stopCaptureWithCompletionHandler:nil];if(!self->_micActive){[self fail:error.localizedDescription?:@"Mac audio could not start."];return;}}else self->_systemActive=YES;[self updateSource];});}];}
 __weak typeof(self) weak=self;_timer=[NSTimer timerWithTimeInterval:ATFrameSeconds repeats:YES block:^(NSTimer *timer){[weak tick];}];[NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];[self updateSource];
}
- (void)tick {
 if(![_state isEqual:@"recording"])return;double now=[self now];
 if(_micActive&&!_engine.isRunning){_micActive=NO;[self releaseMicrophone];if(!_systemActive&&!_systemStarting){[self fail:@"Microphone disconnected."];return;}[self updateSource];}
 // A short jitter buffer aligns callbacks from both devices on the capture clock.
 // Long UI stalls drop stale PCM, never allocate an unbounded catch-up queue.
 if(now-_nextFrame>4){_nextFrame=now-.12;[_pendingFrames removeAllObjects];[self retireCurrentPipe];}
 NSUInteger frames=0;while(_nextFrame+ATFrameSeconds<=now-.12&&frames++<100){AVAudioPCMBuffer *buffer=[_mixer frameAtTime:_nextFrame];[_pendingFrames addObject:@{@"buffer":buffer,@"time":@(_nextFrame)}];_nextFrame+=ATFrameSeconds;}
 while(_pendingFrames.count>200)[_pendingFrames removeObjectAtIndex:0];
 if(!_pipe.retiring&&(now-_pipe.started>=45||_pipe.task.state==SFSpeechRecognitionTaskStateCompleted))[self retireCurrentPipe];
 if(_pipe.retiring){
  if(now-_renewStarted>=1.5&&_pipe.task.state!=SFSpeechRecognitionTaskStateCompleted)[_pipe.task cancel];
  if(_pipe.task.state==SFSpeechRecognitionTaskStateCompleted){[_transcript finishPending];double base=_pendingFrames.count?[_pendingFrames.firstObject[@"time"]doubleValue]:_nextFrame;_pipe=nil;_pipe=[self newPipeAtTime:base];if(!_pipe){[self fail:@"On-device recognition became unavailable during renewal."];return;}}
  else if(now-_renewStarted>4){[self fail:@"Speech recognition could not finish renewing. Press play to retry."];return;}
 }
 if(_pipe&&!_pipe.retiring){NSUInteger consumed=0;for(NSDictionary *frame in _pendingFrames){[self appendMixedFrame:frame pipe:_pipe];consumed++;if(_pipe.retiring)break;}if(consumed)[_pendingFrames removeObjectsInRange:NSMakeRange(0,consumed)];}
 [_transcript pruneAtTime:now];if(now-_lastPublished>=.5){_lastPublished=now;[self publish];}
}
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
 if(stream!=_stream||![_state isEqual:@"recording"]||type!=SCStreamOutputTypeAudio||!CMSampleBufferIsValid(sample)||!CMSampleBufferDataIsReady(sample))return;
 CMAudioFormatDescriptionRef desc=CMSampleBufferGetFormatDescription(sample);if(!desc||CMFormatDescriptionGetMediaType(desc)!=kCMMediaType_Audio)return;
 AVAudioFormat *format=[[AVAudioFormat alloc]initWithCMAudioFormatDescription:desc];AVAudioFrameCount count=(AVAudioFrameCount)CMSampleBufferGetNumSamples(sample);if(!format||!count||count>format.sampleRate*2)return;
 AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc]initWithPCMFormat:format frameCapacity:count];buffer.frameLength=count;
 OSStatus status=CMSampleBufferCopyPCMDataIntoAudioBufferList(sample,0,(int32_t)count,buffer.mutableAudioBufferList);if(status)return;
 [self acceptBuffer:buffer source:@"system" time:CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)) generation:_generation];
}
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {dispatch_async(dispatch_get_main_queue(),^{if(stream!=self->_stream)return;self->_stream=nil;self->_systemActive=NO;self->_systemStarting=NO;if(self->_micActive)[self updateSource];else[self fail:error.localizedDescription?:@"Mac audio stopped."];});}
- (void)releaseMicrophone {if(_engine){if(_tapInstalled)[_engine.inputNode removeTapOnBus:0];_tapInstalled=NO;[_engine stop];_engine=nil;}}
- (void)releaseCapture {[_timer invalidate];_timer=nil;[self releaseMicrophone];SCStream *stream=_stream;_stream=nil;[stream stopCaptureWithCompletionHandler:nil];_micActive=NO;_systemActive=NO;_systemStarting=NO;[_mixer clear];[_pendingFrames removeAllObjects];}
- (void)finishStop:(NSUInteger)generation {
 if(generation!=_generation||![_state isEqual:@"stopping"])return;
 if(_pipe&&_pipe.task.state!=SFSpeechRecognitionTaskStateCompleted){if([self now]-_stopStarted>3){_state=@"error";_message=@"Audio is paused; speech recognition is still finishing. Try play again in a moment.";[self publish];return;}[_pipe.task cancel];__weak typeof(self) weak=self;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[weak finishStop:generation];});return;}
 _pipe=nil;[_transcript finishPending];_state=@"idle";_message=@"Paused · last 30 seconds accompany Send";[self publish];
}
- (void)stop {
 NSAssert(NSThread.isMainThread,@"AudioTranscriber is main-thread confined");if([_state isEqual:@"idle"]||[_state isEqual:@"error"]||[_state isEqual:@"stopping"])return;
 BOOL requesting=[_state isEqual:@"requesting"];_elapsed=requesting?0:[self now]-_started;_state=@"stopping";_stopStarted=[self now];_message=@"Pausing transcription…";[self releaseCapture];if(requesting)++_generation;[_pipe.request endAudio];[_pipe.task cancel];[self publish];[self finishStop:_generation];
}
- (void)fail:(NSString *)message {++_generation;_elapsed=[_state isEqual:@"recording"]?[self now]-_started:_elapsed;[self releaseCapture];[_pipe.request endAudio];[_pipe.task cancel];[_transcript finishPending];_state=@"error";_message=message?:@"Audio transcription stopped.";[self publish];}
- (void)clear {[_transcript clear];[self publish];}
- (void)shutdown {if(_closed)return;_closed=YES;[self fail:@"Transcription ended."];_event=nil;[[NSWorkspace sharedWorkspace].notificationCenter removeObserver:self];}
- (void)dealloc {[[NSWorkspace sharedWorkspace].notificationCenter removeObserver:self];[_timer invalidate];[_engine stop];[_stream stopCaptureWithCompletionHandler:nil];[_pipe.task cancel];}
@end
