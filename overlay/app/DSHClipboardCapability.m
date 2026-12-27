//
//  DSHClipboardCapability.m
//  DSH
//

#import "DSHClipboardCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import <UIKit/UIKit.h>

NSString *const DSHCapabilityClipboard = @"clipboard.access";

static const NSUInteger kMaxClipboardBytes = 1 * 1024 * 1024; // 1 MB

@implementation DSHClipboardCapability

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityClipboard
                                            title:@"Clipboard access"
                                          details:@"Lets the agent read and write the iOS clipboard. iOS itself may ask before a read is shown to the guest."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"POST" path:@"/v1/clipboard" capability:DSHCapabilityClipboard
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        return [self performWithRequest:request.json];
    }];
}

+ (DSHHostBridgeResponse *)performWithRequest:(NSDictionary *)json {
    NSString *action = [json[@"action"] isKindOfClass:NSString.class] ? json[@"action"] : @"write";
    UIPasteboard *pasteboard = UIPasteboard.generalPasteboard;

    if ([action isEqualToString:@"read"]) {
        NSString *text = pasteboard.string;
        // iOS shows its own paste confirmation when this app has not recently
        // written to the pasteboard — that prompt is the system's, and it is
        // also the reason a read can come back empty after a decline.
        if (text == nil)
            return [DSHHostBridgeResponse ok:@{
                @"hasText": @NO,
                @"note": @"The clipboard holds no text right now (or iOS withheld the read). If the user was asked to confirm a paste and declined, ask them to copy again.",
            }];
        if (text.length > kMaxClipboardBytes)
            return [DSHHostBridgeResponse ok:@{
                @"hasText": @YES,
                @"note": [NSString stringWithFormat:@"The clipboard text is %lu characters, above the %lu this route returns. Ask the user to export it as a file instead.",
                          (unsigned long) text.length, (unsigned long) kMaxClipboardBytes],
            }];
        return [DSHHostBridgeResponse ok:@{ @"hasText": @YES, @"text": text }];
    }

    if (![action isEqualToString:@"write"])
        return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                            message:@"`action` must be \"read\" or \"write\"."
                                        recoverable:NO];

    NSString *text = [json[@"text"] isKindOfClass:NSString.class] ? json[@"text"] : nil;
    if (text.length == 0)
        return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                            message:@"Send a JSON body with `action` (\"read\" or \"write\") and, for write, the `text` to place on the clipboard."
                                        recoverable:NO];
    if (text.length > kMaxClipboardBytes)
        return [DSHHostBridgeResponse errorWithStatus:413 code:@"invalid_request"
                                            message:[NSString stringWithFormat:
                                                     @"The text is %lu characters and the clipboard route takes at most %lu. Use the file export tool for larger payloads.",
                                                     (unsigned long) text.length, (unsigned long) kMaxClipboardBytes]
                                        recoverable:NO];

    pasteboard.string = text;
    return [DSHHostBridgeResponse ok:@{ @"written": @YES, @"characters": @(text.length) }];
}

@end
