//
//  DSHClipboardCapability.h
//  DSH
//
//  DSHIOS-Plus: the iOS clipboard, both directions. Upstream can hand files in
//  and out through pickers and dialogs, but the one buffer the user always has
//  at hand — the pasteboard — was out of reach: no way to drop a generated
//  string somewhere any other app can paste it, and no way to read what the
//  user copied into DSH.
//

#import <Foundation/Foundation.h>
@class DSHHostBridge;
@class DSHHostBridgeResponse;

NS_ASSUME_NONNULL_BEGIN

extern NSString *const DSHCapabilityClipboard;

@interface DSHClipboardCapability : NSObject
/// Adds `POST /v1/clipboard` to the bridge.
+ (void)installOn:(DSHHostBridge *)bridge;
/// Reads or writes the general pasteboard; answers are already enveloped.
+ (DSHHostBridgeResponse *)performWithRequest:(NSDictionary *)json;
@end

NS_ASSUME_NONNULL_END
