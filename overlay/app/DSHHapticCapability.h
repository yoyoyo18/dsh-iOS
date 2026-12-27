//
//  DSHHapticCapability.h
//  DSH
//
//  DSHIOS-Plus: lets the agent tap the user's wrist — a haptic as a "done",
//  "attention" or "look here" signal that works when the phone is face down,
//  in a pocket, or the screen is off.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityHaptic;

@interface DSHHapticCapability : NSObject
/// Adds `POST /v1/haptic` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
@end

NS_ASSUME_NONNULL_END
