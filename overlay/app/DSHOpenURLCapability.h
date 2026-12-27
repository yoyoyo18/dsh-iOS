//
//  DSHOpenURLCapability.h
//  DSH
//
//  DSHIOS-Plus: hand a link to iOS itself. Generating a URL is easy in the
//  guest; getting the device to actually open it — Safari, Mail, a map —
//  needed this bridge route. Only http, https and mailto are allowed, so the
//  agent can never reach app-specific or settings schemes on its own.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;
@class DSHHostBridgeResponse;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityOpenURL;

@interface DSHOpenURLCapability : NSObject
/// Adds `POST /v1/open` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
/// Validates and opens one URL; answers are already enveloped.
+ (DSHHostBridgeResponse *)performWithRequest:(NSDictionary *)json;
/// The schemes the route accepts.
+ (NSSet<NSString *> *)allowedSchemes;
@end

NS_ASSUME_NONNULL_END
