#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^ProviderClientEvent)(NSString *type, NSDictionary *payload);

// settings may contain optional meetingContext: a frozen recent-speech snapshot.
// It is framed as untrusted data and trimmed against the final provider text budget.
// meetingContextRequired marks audio-only Sends: retain the question ahead of old history/evidence.
@interface ProviderClient : NSObject

+ (NSString *)instructions;
/// Optional isolated context root for embedding and deterministic tests.
- (instancetype)initWithContextRoot:(nullable NSString *)root;
/// Result contains models and the immutable selection snapshot that authorized the catalog.
+ (void)chatGPTModelsForSelection:(NSDictionary *)selection completion:(void (^)(NSDictionary * _Nullable catalog, NSString * _Nullable error))completion;
/// Explicit synthetic check; runs the current runloop while catalog and both modes complete.
+ (NSDictionary *)verifyChatGPTSelection:(NSDictionary *)selection settings:(NSDictionary *)settings image:(NSString *)image;
+ (nullable NSArray<NSDictionary *> *)parseChatGPTModels:(NSData *)data;
+ (nullable NSString *)validateEndpoint:(NSString *)value;
+ (nullable NSString *)validateSettings:(NSDictionary *)settings key:(NSString *)key mode:(NSString *)mode;

- (void)startWithSettings:(NSDictionary *)settings
                      key:(NSString *)key
                     text:(NSString *)text
                 language:(NSString *)language
                     mode:(NSString *)mode
                    image:(nullable NSString *)dataURL
                      ocr:(NSString *)ocr
                    event:(ProviderClientEvent)event;
- (void)startWithSettings:(NSDictionary *)settings
                      key:(NSString *)key
                     text:(NSString *)text
                 language:(NSString *)language
                     mode:(NSString *)mode
                    image:(nullable NSString *)dataURL
                      ocr:(NSString *)ocr
                requestID:(NSString *)requestID
                    event:(ProviderClientEvent)event;
- (void)setContextOverride:(NSString *)value;
- (NSDictionary *)contextStatus;
- (void)cancel;
- (void)resetContext;

@end

NS_ASSUME_NONNULL_END
