//
//  DSHHapticCapability.m
//  DSH
//

#import "DSHHapticCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import "DSHHarness.h"
#import <UIKit/UIKit.h>

NSString *const DSHCapabilityHaptic = @"haptic.play";

@implementation DSHHapticCapability

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityHaptic
                                            title:@"Play haptics"
                                          details:@"Lets the agent play a short haptic pattern to get your attention."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"POST" path:@"/v1/haptic" capability:DSHCapabilityHaptic
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        NSString *style = request.json[@"style"];
        if (![style isKindOfClass:NSString.class] || style.length == 0)
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"Send a JSON body with `style`: impact, notification or selection."
                                              recoverable:NO];

        DSHRunOnMainSync(^{
            if ([style isEqualToString:@"notification"]) {
                // success | warning | error map onto the system's three
                // notification haptics; anything else is a plain tap.
                UINotificationFeedbackGenerator *generator = [UINotificationFeedbackGenerator new];
                NSString *kind = [request.json[@"type"] isKindOfClass:NSString.class] ? request.json[@"type"] : @"";
                UINotificationFeedbackType type = UINotificationFeedbackTypeSuccess;
                if ([kind isEqualToString:@"warning"]) type = UINotificationFeedbackTypeWarning;
                else if ([kind isEqualToString:@"error"]) type = UINotificationFeedbackTypeError;
                [generator prepare];
                [generator notificationOccurred:type];
            } else if ([style isEqualToString:@"selection"]) {
                UISelectionFeedbackGenerator *generator = [UISelectionFeedbackGenerator new];
                [generator prepare];
                [generator selectionChanged];
            } else {
                // impact is the default: a tap whose strength the agent picks.
                CGFloat intensity = 1.0;
                if ([request.json[@"intensity"] isKindOfClass:NSNumber.class])
                    intensity = MIN(MAX([request.json[@"intensity"] floatValue], 0.1), 1.0);
                UIImpactFeedbackGenerator *generator =
                    [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
                [generator prepare];
                [generator impactOccurredWithIntensity:intensity];
            }
        });
        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] haptic %@", style]];
        return [DSHHostBridgeResponse ok:@{@"played": @YES, @"style": style}];
    }];
}

@end
