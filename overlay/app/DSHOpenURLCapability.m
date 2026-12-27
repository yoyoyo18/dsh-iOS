//
//  DSHOpenURLCapability.m
//  DSH
//

#import "DSHOpenURLCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import "DSHHarness.h"
#import <UIKit/UIKit.h>

NSString *const DSHCapabilityOpenURL = @"open.url";

@implementation DSHOpenURLCapability

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityOpenURL
                                            title:@"Open links"
                                          details:@"Lets the agent open http, https and mailto links on the device. Only these schemes are allowed."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"POST" path:@"/v1/open" capability:DSHCapabilityOpenURL
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        return [self performWithRequest:request.json];
    }];
}

+ (NSSet<NSString *> *)allowedSchemes {
    // Deliberately narrow: http(s) and mailto cover "open this page" and
    // "start an email draft". Everything else — app schemes, settings://,
    // shortcuts:// — stays out of the agent's reach.
    return [NSSet setWithArray:@[ @"http", @"https", @"mailto" ]];
}

+ (DSHHostBridgeResponse *)performWithRequest:(NSDictionary *)json {
    NSString *raw = [json[@"url"] isKindOfClass:NSString.class] ? json[@"url"] : nil;
    if (raw.length == 0)
        return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                            message:@"Send a JSON body with `url`, an absolute http, https or mailto address."
                                        recoverable:NO];
    if (raw.length > 2048)
        return [DSHHostBridgeResponse errorWithStatus:413 code:@"invalid_request"
                                            message:@"The URL is longer than 2048 characters."
                                        recoverable:NO];

    NSURL *url = [NSURL URLWithString:raw];
    NSString *scheme = url.scheme.lowercaseString;
    if (url == nil || scheme.length == 0 || ![self.allowedSchemes containsObject:scheme])
        return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                            message:[NSString stringWithFormat:
                                                     @"Only http, https and mailto links can be opened — not %@.",
                                                     scheme.length ? scheme : @"that address"]
                                        recoverable:NO];

    __block BOOL opened = NO;
    __block BOOL answered = NO;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    DSHRunOnMainSync(^{
        [UIApplication.sharedApplication openURL:url
                                         options:@{}
                               completionHandler:^(BOOL done) {
            opened = done;
            answered = YES;
            dispatch_semaphore_signal(semaphore);
        }];
    });
    // `openURL` answers quickly in practice; a generous cap keeps a wedged
    // completion from hanging the harness turn forever.
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t) (10 * NSEC_PER_SEC)));
    if (!answered)
        return [DSHHostBridgeResponse errorWithStatus:409 code:@"timeout"
                                            message:@"iOS did not answer the open request. The link may still have opened; ask the user before retrying."
                                        recoverable:YES];
    if (!opened)
        return [DSHHostBridgeResponse errorWithStatus:409 code:@"unavailable"
                                            message:@"iOS refused to open that link (no handler, or DSH is in the background)."
                                        recoverable:YES];

    [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] opened %@", url.absoluteString]];
    return [DSHHostBridgeResponse ok:@{ @"opened": @YES, @"url": url.absoluteString ?: raw }];
}

@end
