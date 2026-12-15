// The React Native apps' Bench native module on iOS: the JavaScript side's
// calls to the bench host (BenchHost.swift; benchmarks/README.md). Copied
// into each React Native project by //tools/bench (APPNAME replaced: the
// app target's generated Swift header, which declares BenchHost).

#import <React/RCTBridgeModule.h>
#import "APPNAME-Swift.h"

@interface Bench : NSObject <RCTBridgeModule>
@end

@implementation Bench
RCT_EXPORT_MODULE()

+ (BOOL)requiresMainQueueSetup { return YES; }
- (dispatch_queue_t)methodQueue { return dispatch_get_main_queue(); }

RCT_EXPORT_METHOD(contentReady) { [[BenchHost shared] contentReady]; }
RCT_EXPORT_METHOD(begin:(NSString *)kind) { [[BenchHost shared] begin:kind]; }
RCT_EXPORT_METHOD(changed:(NSString *)kind) { [[BenchHost shared] changed:kind]; }
@end
