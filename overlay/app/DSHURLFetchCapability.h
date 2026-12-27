//
//  DSHURLFetchCapability.h
//  DSH
//
//  DSHIOS-Plus: fetches any web resource through the app's network stack and
//  returns the raw response. Where the download route hands over files, this
//  one is for pages and APIs: the agent sees the status code and headers and
//  decides what the body means.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityWebFetch;

@interface DSHURLFetchCapability : NSObject
/// Adds `GET /v1/url/fetch` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
@end

NS_ASSUME_NONNULL_END
