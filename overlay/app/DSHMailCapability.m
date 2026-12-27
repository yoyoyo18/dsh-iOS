//
//  DSHMailCapability.m
//  DSH
//

#import "DSHMailCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import "DSHCallConfirmation.h"
#import "DSHHarness.h"
#import <MessageUI/MessageUI.h>
#import <UIKit/UIKit.h>

NSString *const DSHCapabilityMail = @"mail.compose";

static const NSUInteger kMaxRecipients = 10;
static const NSUInteger kMaxSubject = 500;
static const NSUInteger kMaxBody = 50000;

/// The mail view controller's delegate must outlive the presentation, and the
/// route returns before the user has even looked at the draft — so a process
/// wide helper holds the delegate callbacks. It only logs; the outcome of a
/// draft is the user's business.
@interface DSHMailPresenter : NSObject <MFMailComposeViewControllerDelegate>
@end

@implementation DSHMailPresenter

- (void)mailComposeController:(MFMailComposeViewController *)controller
          didFinishWithResult:(MFMailComposeResult)result
                        error:(NSError *)error {
    // Nothing is reported back to the agent: whether the mail went out is the
    // user's to tell. The log keeps the fact locally, for the Activity screen.
    [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] mail draft closed (result %ld)",
                                   (long) result]];
    [controller dismissViewControllerAnimated:YES completion:nil];
}

@end

@implementation DSHMailCapability

+ (nullable UIViewController *)topViewController {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive)
            continue;
        for (UIWindow *candidate in ((UIWindowScene *) scene).windows)
            if (candidate.isKeyWindow) { window = candidate; break; }
        if (window) break;
    }
    UIViewController *controller = window.rootViewController;
    while (controller.presentedViewController)
        controller = controller.presentedViewController;
    return controller;
}

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityMail
                                            title:@"Compose email drafts"
                                          details:@"Lets the agent open Mail with a prepared draft. You read it and send it yourself."
                                             gate:DSHCapabilityGatePerCall
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"POST" path:@"/v1/mail" capability:DSHCapabilityMail
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        if (![MFMailComposeViewController canSendMail])
            return [DSHHostBridgeResponse errorWithStatus:409 code:@"unavailable"
                                                  message:@"No mail account is set up on this device, so Mail cannot compose a draft. Use the share tool to hand the text to the user instead."
                                              recoverable:YES];

        // `to` accepts one address or a list; everything is validated here so
        // the confirmation can show exactly what will be drafted.
        NSArray *to = nil;
        id askedTo = request.json[@"to"];
        if ([askedTo isKindOfClass:NSString.class])
            to = @[askedTo];
        else if ([askedTo isKindOfClass:NSArray.class])
            to = askedTo;
        NSMutableArray *recipients = [NSMutableArray array];
        for (id entry in to) {
            if (![entry isKindOfClass:NSString.class] || entry.length == 0 || ![entry containsString:@"@"])
                return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                      message:[NSString stringWithFormat:@"“%@” is not an email address.", entry]
                                                  recoverable:NO];
            if (recipients.count >= kMaxRecipients)
                return [DSHHostBridgeResponse errorWithStatus:413 code:@"invalid_request"
                                                      message:[NSString stringWithFormat:
                                                               @"The mail route takes at most %lu recipients.", (unsigned long) kMaxRecipients]
                                                  recoverable:NO];
            [recipients addObject:entry];
        }
        if (recipients.count == 0)
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"Send a JSON body with `to` (an address or a list of them), and optional `subject` and `body`."
                                              recoverable:NO];
        NSString *subject = [request.json[@"subject"] isKindOfClass:NSString.class] ? request.json[@"subject"] : @"";
        NSString *body = [request.json[@"body"] isKindOfClass:NSString.class] ? request.json[@"body"] : @"";
        BOOL isHTML = [request.json[@"isHTML"] isKindOfClass:NSNumber.class] ? [request.json[@"isHTML"] boolValue] : NO;
        if (subject.length > kMaxSubject)
            return [DSHHostBridgeResponse errorWithStatus:413 code:@"invalid_request"
                                                  message:[NSString stringWithFormat:
                                                           @"The subject is %lu characters and takes at most %lu.",
                                                           (unsigned long) subject.length, (unsigned long) kMaxSubject]
                                              recoverable:NO];
        if (body.length > kMaxBody)
            return [DSHHostBridgeResponse errorWithStatus:413 code:@"invalid_request"
                                                  message:[NSString stringWithFormat:
                                                           @"The body is %lu characters and takes at most %lu.",
                                                           (unsigned long) body.length, (unsigned long) kMaxBody]
                                              recoverable:NO];

        // Per-call confirmation, in DSH's sentence, with the agent-chosen text
        // made display-safe — a draft is exactly the place where a persuasive
        // body must not be able to pose as the alert.
        NSString *detail = [NSString stringWithFormat:
                            @"DSH wants to prepare an email to %@\n\nSubject: %@\n\n%@",
                            [recipients componentsJoinedByString:@", "],
                            DSHDisplayValue(subject, 120),
                            DSHDisplayValue(body, 300)];
        DSHConfirmationOutcome outcome = [DSHCallConfirmation confirmTitle:@"Compose this email?" detail:detail
                                                               capability:DSHCapabilityMail];
        DSHHostBridgeResponse *declined =
            [DSHCallConfirmation refusalFor:outcome
                                     action:[NSString stringWithFormat:@"preparing an email to %@",
                                             DSHDisplayValue(recipients.firstObject, 60)]];
        if (declined)
            return declined;

        static dispatch_once_t once;
        static DSHMailPresenter *presenter;
        dispatch_once(&once, ^{ presenter = [DSHMailPresenter new]; });

        __block BOOL presented = NO;
        DSHRunOnMainSync(^{
            UIViewController *top = [self topViewController];
            if (top == nil)
                return;
            MFMailComposeViewController *composer = [MFMailComposeViewController new];
            composer.mailComposeDelegate = presenter;
            [composer setToRecipients:recipients];
            if (subject.length) [composer setSubject:subject];
            if (body.length) [composer setMessageBody:body isHTML:isHTML];
            // An iPad presents this as a popover and needs somewhere to point.
            composer.popoverPresentationController.sourceView = top.view;
            composer.popoverPresentationController.sourceRect =
                CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMaxY(top.view.bounds) - 1, 1, 1);
            composer.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionDown;
            [top presentViewController:composer animated:YES completion:nil];
            presented = YES;
        });
        if (!presented)
            return [DSHHostBridgeResponse errorWithStatus:409 code:@"unavailable"
                                                  message:@"DSH is not in the foreground, so it cannot open Mail. Ask the user to open DSH and try again."
                                              recoverable:YES];

        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] mail draft opened (%lu recipients)",
                                       (unsigned long) recipients.count]];
        // The route ends here: the draft stays open for as long as the user
        // needs, and nobody reports what they did with it.
        return [DSHHostBridgeResponse ok:@{
            @"presented": @YES,
            @"note": @"Mail is open with the draft. You write it, the user reads, edits and sends it — whether they sent anything is not reported.",
        }];
    }];
}

@end
