//
//  DSHDownloadCapability.m
//  DSH
//

#import "DSHDownloadCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import "DSHHarness.h"

NSString *const DSHCapabilityDownload = @"download.fetch";

/// Big enough for any document the guest can realistically work with (the
/// root filesystem itself is under 100 MB, and the answer travels through the
/// loopback bridge and back as JSON), small enough that one call cannot fill
/// memory.
static const NSUInteger kMaxBytes = 8 * 1024 * 1024;

static const NSTimeInterval kRequestTimeout = 60;
static const NSTimeInterval kResourceTimeout = 300;

/// Keeps a name to something a filesystem accepts: one path component, no
/// control characters, bounded length.
static NSString *SanitizeFileName(NSString *raw) {
    if (![raw isKindOfClass:NSString.class]) raw = @"";
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet
        alphanumericCharacterSet];
    [allowed addCharactersInString:@"._- "];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < raw.length && out.length < 120; i++) {
        unichar c = [raw characterAtIndex:i];
        NSString *ch = [NSString stringWithCharacters:&c length:1];
        if (c == '/' || c == 92 || c == ':' || c < 32) // 92 is the backslash
            [out appendString:@"-"];
        else if ([allowed characterIsMember:c])
            [out appendString:ch];
    }
    NSString *trimmed = [out stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceCharacterSet]];
    return trimmed.length ? trimmed : @"download.bin";
}

@implementation DSHDownloadCapability

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityDownload
                                            title:@"Download files"
                                          details:@"Lets the agent fetch a file through the app and read it in the workspace."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"POST" path:@"/v1/download" capability:DSHCapabilityDownload
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        NSString *urlString = request.json[@"url"];
        if (![urlString isKindOfClass:NSString.class] || urlString.length == 0)
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"Send a JSON body with `url`."
                                              recoverable:NO];
        NSURL *url = [NSURL URLWithString:urlString];
        NSString *scheme = url.scheme.lowercaseString;
        if (url.host.length == 0 || (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]))
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"`url` must be an absolute http or https address."
                                              recoverable:NO];

        NSString *askedName = request.json[@"name"];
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
                                                  message:@"The download did not finish within five minutes."
                                              recoverable:YES];
        if (error)
            return [DSHHostBridgeResponse errorWithStatus:502 code:@"network"
                                                  message:[NSString stringWithFormat:@"The download failed: %@",
                                                           error.localizedDescription ?: @"unknown error"]
                                              recoverable:YES];

        NSHTTPURLResponse *http = (NSHTTPURLResponse *) response;
        if (![http isKindOfClass:NSHTTPURLResponse.class] || http.statusCode >= 400)
            return [DSHHostBridgeResponse errorWithStatus:502 code:@"http_status"
                                                  message:[NSString stringWithFormat:
                                                           @"The server answered %ld, so there is no file to hand over. "
                                                           "Use the url_fetch tool to inspect the response itself.",
                                                           (long) (http.statusCode)]
                                              recoverable:YES];
        if (data.length > kMaxBytes)
            return [DSHHostBridgeResponse errorWithStatus:413 code:@"too_large"
                                                  message:[NSString stringWithFormat:
                                                           @"That file is %llu bytes and the download route takes at most %lu.",
                                                           (unsigned long long) data.length, (unsigned long) kMaxBytes]
                                              recoverable:NO];
        if (data.length == 0)
            return [DSHHostBridgeResponse errorWithStatus:502 code:@"empty"
                                                  message:@"The server answered with an empty body."
                                              recoverable:YES];

        // The agent asked for a name; otherwise guess from the URL, then from
        // Content-Disposition, then a plain default.
        NSString *name = [askedName isKindOfClass:NSString.class] && askedName.length
                         ? SanitizeFileName(askedName)
                         : SanitizeFileName(url.lastPathComponent);
        if ([name isEqualToString:@"download.bin"]) {
            NSString *disposition = [http.allHeaderFields[@"Content-Disposition"] isKindOfClass:NSString.class]
                                    ? http.allHeaderFields[@"Content-Disposition"] : @"";
            NSRange filenameRange = [disposition rangeOfString:@"filename="];
            if (filenameRange.location != NSNotFound) {
                NSString *candidate = [disposition substringFromIndex:
                                       NSMaxRange(filenameRange)];
                candidate = [candidate componentsSeparatedByString:@";"].firstObject ?: @"";
                candidate = [candidate stringByTrimmingCharactersInSet:
                             [NSCharacterSet characterSetWithCharactersInString:
                              [NSString stringWithFormat:@"%c ", 34]]]; // 34 is a double quote
                if (candidate.length)
                    name = SanitizeFileName(candidate);
            }
        }

        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] downloaded %@ (%@)",
                                       name, [NSByteCountFormatter stringFromByteCount:(long long) data.length
                                                                            countStyle:NSByteCountFormatterCountStyleFile]]];
        return [DSHHostBridgeResponse ok:@{
            @"name": name,
            @"bytes": @(data.length),
            @"base64": [data base64EncodedStringWithOptions:0],
            @"contentType": [http.allHeaderFields[@"Content-Type"] isKindOfClass:NSString.class]
                            ? http.allHeaderFields[@"Content-Type"] : @"",
        }];
    }];
}

@end
