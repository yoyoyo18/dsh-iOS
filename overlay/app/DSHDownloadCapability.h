//
//  DSHDownloadCapability.h
//  DSH
//
//  DSHIOS-Plus: fetches a file through the app's network stack and hands it to
//  the agent base64-encoded, for when the guest's curl cannot reach a host or
//  the user wants the download to happen under the app's own TLS stack.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityDownload;

@interface DSHDownloadCapability : NSObject
/// Adds `POST /v1/download` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
@end

NS_ASSUME_NONNULL_END
