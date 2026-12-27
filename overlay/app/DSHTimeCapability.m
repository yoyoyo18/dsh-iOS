//
//  DSHTimeCapability.m
//  DSH
//

#import "DSHTimeCapability.h"
#import "DSHCapability.h"
#import "DSHHostBridge.h"

NSString *const DSHCapabilityTime = @"time.read";

@implementation DSHTimeCapability

+ (void)installOn:(DSHHostBridge *)bridge {
    [DSHCapabilityRegistry.shared registerCapability:
        [[DSHCapability alloc] initWithIdentifier:DSHCapabilityTime
                                            title:@"Device clock"
                                          details:@"Lets the agent read the device's current time and time zone."
                                             gate:DSHCapabilityGateEnabledOnly
                                 enabledByDefault:YES
                                        available:YES]];

    [bridge registerRoute:@"GET" path:@"/v1/time" capability:DSHCapabilityTime
                  handler:^DSHHostBridgeResponse *(DSHHostBridgeRequest *request) {
        return [DSHHostBridgeResponse ok:[self snapshot]];
    }];
}

+ (NSDictionary *)snapshot {
    NSDate *now = [NSDate date];
    NSTimeZone *zone = NSTimeZone.localTimeZone;

    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.timeZone = zone;
    NSString *iso = [formatter stringFromDate:now];

    NSCalendar *calendar = [NSCalendar currentCalendar];
    return @{
        // ISO 8601 with the device's UTC offset baked in, so the agent never
        // has to guess whether "10:30" means here or UTC.
        @"iso": iso ?: @"",
        @"epochSeconds": @(round(now.timeIntervalSince1970)),
        @"timeZone": zone.name ?: @"",
        @"utcOffsetSeconds": @((NSInteger) zone.secondsFromGMT),
        // Wall-clock time, the form a person answers with.
        @"localTime": [NSDateFormatter localizedStringFromDate:now
                                                     dateStyle:NSDateFormatterNoStyle
                                                     timeStyle:NSDateFormatterShortStyle] ?: @"",
        @"localDate": [NSDateFormatter localizedStringFromDate:now
                                                     dateStyle:NSDateFormatterMediumStyle
                                                     timeStyle:NSDateFormatterNoStyle] ?: @"",
        @"calendarIdentifier": calendar.calendarIdentifier ?: @"",
        @"firstWeekday": @(calendar.firstWeekday),
        @"uptimeSeconds": @(round(NSProcessInfo.processInfo.systemUptime)),
    };
}

@end
