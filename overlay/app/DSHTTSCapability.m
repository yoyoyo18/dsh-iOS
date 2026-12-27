//
//  DSHTTSCapability.m
//  DSH
//

#import "DSHTTSCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"
#import "DSHHarness.h"
#import <AVFoundation/AVFoundation.h>

NSString *const DSHCapabilitySpeak = @"tts.speak";

/// Same bound as the share route: long enough for a real answer, short enough
/// that the user is not stuck listening to a monologue.
static const NSUInteger kMaxCharacters = 4000;

/// Bounded so a turn cannot hang forever on speech nobody hears (the app in
/// the background cannot play audio without a background-audio entitlement).
static const NSTimeInterval kSpeechTimeout = 120;

/// One speaker object for the process; it receives the synthesizer's
/// callbacks and signals whichever route is waiting.
@interface DSHTTSSpeaker : NSObject <AVSpeechSynthesizerDelegate>
@property (nonatomic) dispatch_semaphore_t done;
@property (nonatomic) BOOL finished;
@end

@implementation DSHTTSSpeaker

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer
didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    self.finished = YES;
    if (self.done) dispatch_semaphore_signal(self.done);
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer
didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    self.finished = NO;
    if (self.done) dispatch_semaphore_signal(self.done);
}

@end

@implementation DSHTTSCapability

+ (AVSpeechSynthesizer *)synthesizer {
    static AVSpeechSynthesizer *synthesizer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        synthesizer = [[AVSpeechSynthesizer alloc] init];
    });
    return synthesizer;
}

+ (DSHTTSSpeaker *)speaker {
    static DSHTTSSpeaker *speaker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        speaker = [DSHTTSSpeaker new];
        [self synthesizer].delegate = speaker;
    });
    return speaker;
}

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilitySpeak
                                            title:@"Speak text aloud"
                                          details:@"Lets the agent read short text out loud through the speaker."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"POST" path:@"/v1/tts" capability:DSHCapabilitySpeak
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        NSString *text = request.json[@"text"];
        if (![text isKindOfClass:NSString.class] || text.length == 0)
            return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                  message:@"Send a JSON body with a non-empty `text`."
                                              recoverable:NO];
        if (text.length > kMaxCharacters)
            return [DSHHostBridgeResponse errorWithStatus:413 code:@"invalid_request"
                                                  message:[NSString stringWithFormat:
                                                           @"That is %lu characters and the speak route takes at most %lu.",
                                                           (unsigned long) text.length, (unsigned long) kMaxCharacters]
                                              recoverable:NO];

        BOOL interrupt = [request.json[@"interrupt"] isKindOfClass:NSNumber.class]
                         ? [request.json[@"interrupt"] boolValue] : NO;
        // AVSpeechUtterance rates run 0.0 (slowest) to 1.0 (fastest), 0.5 default.
        float rate = 0.5;
        if ([request.json[@"rate"] isKindOfClass:NSNumber.class]) {
            float asked = [request.json[@"rate"] floatValue];
            rate = MIN(MAX(asked, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate);
        }
        NSString *language = nil;
        if ([request.json[@"language"] isKindOfClass:NSString.class]) {
            language = request.json[@"language"];
            AVSpeechSynthesisVoice *voice = [AVSpeechSynthesisVoice voiceWithLanguage:language];
            if (voice == nil)
                return [DSHHostBridgeResponse errorWithStatus:400 code:@"invalid_request"
                                                      message:[NSString stringWithFormat:@"No speech voice is installed for language “%@”.", language]
                                                  recoverable:NO];
        }

        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSString *problem = nil;
        DSHRunOnMainSync(^{
            AVSpeechSynthesizer *synthesizer = [self synthesizer];
            DSHTTSSpeaker *speaker = [self speaker];
            if (synthesizer.isSpeaking) {
                if (!interrupt) {
                    problem = @"speaking";
                    return;
                }
                [synthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
            }
            AVSpeechUtterance *utterance =
                [[AVSpeechUtterance alloc] initWithString:text];
            utterance.rate = rate;
            if (language) {
                AVSpeechSynthesisVoice *voice = [AVSpeechSynthesisVoice voiceWithLanguage:language];
                if (voice) utterance.voice = voice;
            }
            speaker.done = done;
            speaker.finished = NO;
            [synthesizer speakUtterance:utterance];
        });
        if ([problem isEqualToString:@"speaking"])
            return [DSHHostBridgeResponse errorWithStatus:409 code:@"busy"
                                                  message:@"DSH is already speaking. Pass `interrupt: true` to replace the current speech, or wait for it to finish."
                                              recoverable:YES];

        BOOL waited = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t) (kSpeechTimeout * NSEC_PER_SEC))) == 0;
        BOOL completed = waited && [self speaker].finished;
        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[bridge] tts %@",
                                       completed ? @"finished" : (waited ? @"cancelled" : @"timed out")]];
        NSMutableDictionary *out = [@{
            @"spoken": @YES,
            @"completed": @(completed),
            @"language": language ?: AVSpeechSynthesisVoice.currentLanguageCode ?: @"",
        } mutableCopy];
        if (!completed)
            out[@"note"] = waited
                ? @"Speech was interrupted or stopped before it finished."
                : @"The speech did not finish within two minutes; it may still be playing, or the app went to the background.";
        return [DSHHostBridgeResponse ok:out];
    }];
}

@end
