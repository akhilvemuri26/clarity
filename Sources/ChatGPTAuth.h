#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface ChatGPTAuth : NSObject
+ (instancetype)shared;
- (BOOL)hasCredentials;
/// Includes a pending private rotation that must be verified before access is returned.
- (BOOL)canResolveAccessToken;
- (NSString *)accountLabel;
- (NSString *)activeRegistrationID;
/// Opaque registration and persisted selection version; rejects switches away and back.
- (NSDictionary *)selectionSnapshot;
- (BOOL)isSelectionCurrent:(NSDictionary *)snapshot;
/// Runs a short local commit under the account-state cross-process lock. Do not reenter auth mutations.
- (BOOL)performIfSelectionCurrent:(NSDictionary *)snapshot action:(void (^)(void))action;
- (void)disconnectWithCompletion:(void (^)(NSString * _Nullable error))completion;
/// Each item contains only id, label, and active. Tokens never leave this module except via withAccessToken:.
- (NSArray<NSDictionary *> *)accounts;
- (BOOL)selectAccount:(NSString *)identifier error:(NSError * _Nullable * _Nullable)error;
/// Reauthorize the selected registration, or register the first account.
- (void)beginAuthorizationOpeningBrowser:(void (^)(NSURL *url))open completion:(void (^)(NSString * _Nullable error))completion;
- (void)beginAuthorizationForNewAccountOpeningBrowser:(void (^)(NSURL *url))open completion:(void (^)(NSString * _Nullable error))completion;
- (void)beginAuthorizationForAccountIdentifier:(NSString *)identifier openingBrowser:(void (^)(NSURL *url))open completion:(void (^)(NSString * _Nullable error))completion;
- (void)cancelAuthorization;
/// Callbacks use the main queue. registrationID is the issued OAuth client ID.
- (void)withAccessToken:(void (^)(NSString * _Nullable token, NSString * _Nullable registrationID, NSString * _Nullable error))completion;
@end
NS_ASSUME_NONNULL_END
