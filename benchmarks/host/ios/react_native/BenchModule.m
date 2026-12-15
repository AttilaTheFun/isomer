// The React Native apps' Bench native module on iOS (as BenchModule.kt is on
// Android): the JavaScript side's calls to the bench host
// (benchmarks/README.md), on the main queue, where the host lives. Built
// into the BenchHost pod (its ReactNative subspec).

#import <React/RCTBridgeModule.h>

#import "BenchHost-Swift.h"

@interface BenchModule : NSObject <RCTBridgeModule>
@end

@implementation BenchModule

RCT_EXPORT_MODULE(Bench)

+ (BOOL)requiresMainQueueSetup {
  return YES;
}

- (dispatch_queue_t)methodQueue {
  return dispatch_get_main_queue();
}

RCT_EXPORT_METHOD(contentReady) {
  [BenchHost.shared contentReady];
}

RCT_EXPORT_METHOD(begin:(NSString *)kind) {
  [BenchHost.shared begin:kind];
}

RCT_EXPORT_METHOD(changed:(NSString *)kind) {
  [BenchHost.shared changed:kind];
}

@end
