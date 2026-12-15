// The Flutter apps' iOS app delegate: the bench host watches every window's
// touches, and the Dart side reaches it over the "bench" channel
// (benchmarks/README.md). Copied into each Flutter project by //tools/bench.

import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        BenchHost.shared.install()
        GeneratedPluginRegistrant.register(with: self)
        if let controller = window?.rootViewController as? FlutterViewController {
            FlutterMethodChannel(name: "bench", binaryMessenger: controller.binaryMessenger)
                .setMethodCallHandler { call, result in
                    switch call.method {
                    case "contentReady": BenchHost.shared.contentReady()
                    case "begin": BenchHost.shared.begin(call.arguments as? String ?? "")
                    case "changed": BenchHost.shared.changed(call.arguments as? String ?? "")
                    default: break
                    }
                    result(nil)
                }
        }
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
}
