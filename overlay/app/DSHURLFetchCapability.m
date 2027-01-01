//
//  DSHURLFetchCapability.m
//  DSH
//

#import "DSHURLFetchCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import "DSHHarness.h"

NSString *const DSHCapabilityWebFetch = @"web.fetch";

/// Pages and API answers; smaller than the download cap because the point
/// here is reading, not storage.
static const NSUInteger kMaxBytes = 4 * 1024 * 1024;

static const NSTimeInterval kRequestTimeout = 30;
static const NSTimeInterval kResourceTimeout = 120;

@implementation DSHURLFetchCapability

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityWebFetch
                                            title:@"Fetch web pages"
                                          details:@"Lets the agent fetch a URL through the app and read the response."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"GET" path:@"/v1/url/fetch" capability:DSHCapabilityWebFetch
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        NSString *urlString = request.query[@"url"];
        if (![urlString isKindOfClass:NSString.class] || urlString.length == 0)
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"Send ?url=… with an absolute http or https address."
                                              recoverable:NO];
        NSURL *url = [NSURL URLWithString:urlString];
        NSString *scheme = url.scheme.lowercaseString;
        if (url.host.length == 0 || (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]))
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"`url` must be an absolute http or https address."
                                              recoverable:NO];

        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration defaultSessionConfiguration];
        configuration.timeoutIntervalForRequest = kRequestTimeout;
        configuration.timeoutIntervalForResource = kResourceTimeout;

        __block NSData *data = nil;
        __block NSURLResponse *response = nil;
        __block NSError *error = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [[[NSURLSession sessionWithConfiguration:configuration]
             dataTaskWithURL:url
           completionHandler:^(NSData *received, NSURLResponse *receivedResponse, NSError *receivedError) {
            data = received;
            response = receivedResponse;
            error = receivedError;
            dispatch_semaphore_signal(done);
        }] resume];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW,
                                    (int64_t) (kResourceTimeout * NSEC_PER_SEC))) != 0)
            return [DSHHostBridgeResponse errorWithStatus:504 code:@"timeout"
                                                  message:@"The fetch did not finish within two minutes."
                                              recoverable:YES];
        if (error)
            return [DSHHostBridgeResponse errorWithStatus:502 code:@"network"
                                                  message:[NSString stringWithFormat:@"The fetch failed: %@",
                                                           error.localizedDescription ?: @"unknown error"]
                                              recoverable:YES];

        NSHTTPURLResponse *http = (NSHTTPURLResponse *) response;
        if (![http isKindOfClass:NSHTTPURLResponse.class])
            return [DSHHostBridgeResponse errorWithStatus:502 code:@"network"
                                                  message:@"The address did not answer with HTTP."
                                              recoverable:NO];
        if (data.length > kMaxBytes)
            return [DSHHostBridgeResponse errorWithStatus:413 code:@"too_large"
                                                  message:[NSString stringWithFormat:
                                                           @"That response is %llu bytes and the url_fetch route takes at most %lu.",
                                                           (unsigned long long) data.length, (unsigned long) kMaxBytes]
                                              recoverable:NO];

        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] url_fetch %@ → %ld",
                                       url.host, (long) http.statusCode]];
        return [DSHHostBridgeResponse ok:@{
            @"status": @(http.statusCode),
            @"finalURL": http.URL.absoluteString ?: urlString,
            @"contentType": [http.allHeaderFields[@"Content-Type"] isKindOfClass:NSString.class]
                            ? http.allHeaderFields[@"Content-Type"] : @"",
            @"bytes": @(data.length),
            @"base64": [data base64EncodedStringWithOptions:0],
        }];
    }];
}

@end
