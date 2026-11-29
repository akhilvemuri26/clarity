#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface ContextStore : NSObject
@property(nonatomic, readonly, copy) NSString *root;
+ (NSString *)defaultRoot;
- (instancetype)initWithRoot:(nullable NSString *)root;
+ (NSString *)routeForText:(NSString *)text ocr:(NSString *)ocr override:(NSString *)override previous:(NSString *)previous;
+ (NSString *)codingInstructions;
// Immutable dictionaries: task, instructions, sources, sourceNames, status, packVersion.
// Sources contain only safe IDs/names, line ranges, content hash and untrusted text.
- (NSDictionary *)prepareForText:(NSString *)text ocr:(NSString *)ocr override:(NSString *)override previous:(NSString *)previous history:(NSArray<NSDictionary *> *)history language:(NSString *)language;
- (void)resetSession;
- (nullable NSDictionary *)previewInterviewBundle:(NSString *)file error:(NSError **)error;
- (nullable NSDictionary *)importInterviewCandidate:(NSDictionary *)candidate confirmedSHA256:(NSString *)sha error:(NSError **)error;
- (BOOL)rollbackInterview:(NSError **)error;
- (nullable NSDictionary *)importFile:(NSString *)file pack:(NSString *)pack error:(NSError **)error;
- (nullable NSDictionary *)addNote:(NSString *)note pack:(NSString *)pack error:(NSError **)error;
- (BOOL)removeSource:(NSString *)source pack:(NSString *)pack error:(NSError **)error;
- (nullable NSArray<NSDictionary *> *)listWithError:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
