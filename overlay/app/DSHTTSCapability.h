//
//  DSHTTSCapability.h
//  DSH
//
//  DSHIOS-Plus: lets the agent read a short answer out loud through the
//  speaker, for when the user is not looking at the screen — a recipe step
//  read while cooking, a timer confirmation, a summary on a walk.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilitySpeak;

@interface DSHTTSCapability : NSObject
/// Adds `POST /v1/tts` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
@end

NS_ASSUME_NONNULL_END
