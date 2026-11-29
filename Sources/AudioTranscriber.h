#import <Foundation/Foundation.h>
@class AVAudioPCMBuffer;
NS_ASSUME_NONNULL_BEGIN
typedef void (^AudioTranscriberEvent)(NSString *type, NSDictionary *payload);
// Public APIs are main-thread confined. Construction/status never request capture.
@interface AudioTranscriber : NSObject
- (instancetype)initWithEvent:(nullable AudioTranscriberEvent)event;
- (NSDictionary *)status;
- (void)startWithSource:(NSString *)source locale:(NSString *)locale;
- (void)stop;
- (void)clear;
- (NSString *)recentTranscriptForSeconds:(NSTimeInterval)seconds limit:(NSUInteger)limit;
- (NSString *)transcriptSnapshotWithLimit:(NSUInteger)limit;
- (void)shutdown;
@end
// Pure timestamped models shared by production and non-recording regression tests.
@interface AudioTranscriptBuffer : NSObject
- (void)updateWords:(NSArray<NSDictionary *> *)words request:(NSString *)request source:(NSString *)source final:(BOOL)final now:(double)now;
- (NSString *)recentForSeconds:(double)seconds limit:(NSUInteger)limit now:(double)now;
- (void)pruneAtTime:(double)now;
- (NSArray<NSDictionary *> *)segments;
- (void)finishPending;
- (void)clear;
@end
@interface AudioPCMMixer : NSObject
- (void)addBuffer:(AVAudioPCMBuffer *)buffer source:(NSString *)source atTime:(double)time;
- (AVAudioPCMBuffer *)frameAtTime:(double)time;
- (void)clear;
- (NSUInteger)queuedSamples;
@end
NS_ASSUME_NONNULL_END
