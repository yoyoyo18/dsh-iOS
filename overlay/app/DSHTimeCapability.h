//
//  DSHTimeCapability.h
//  DSH
//
//  DSHIOS-Plus: the device's own clock, in its own time zone. An agent that
//  plans anything ("remind me at six", "what is on tomorrow") needs to know
//  what "now" means here — the guest clock and the user's clock can drift.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityTime;

@interface DSHTimeCapability : NSObject
/// Adds `GET /v1/time` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
/// The payload `/v1/time` returns (also used by tests).
+ (NSDictionary *)snapshot;
@end

NS_ASSUME_NONNULL_END
