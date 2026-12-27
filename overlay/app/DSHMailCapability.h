//
//  DSHMailCapability.h
//  DSH
//
//  DSHIOS-Plus: opens Mail with a draft the agent prepared. The user reads
//  it, edits it, and presses send themselves — DSH never sends anything, and
//  never learns whether they did.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityMail;

@interface DSHMailCapability : NSObject
/// Adds `POST /v1/mail` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
@end

NS_ASSUME_NONNULL_END
