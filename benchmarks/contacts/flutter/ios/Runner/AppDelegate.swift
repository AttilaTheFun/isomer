// The Flutter apps' iOS app delegate: the bench host watches every window's
// touches, and the Dart side reaches it over the "bench" channel
// (benchmarks/README.md). The same file in each Flutter project.

import BenchHost
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        BenchHost.shared.install()
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    // With scenes the engine comes up after launch: the plugins and the
    // channel are registered with it here, as Flutter's template does.
    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "Bench") else { return }
        FlutterMethodChannel(name: "bench", binaryMessenger: registrar.messenger())
            .setMethodCallHandler { call, result in
                // Flutter calls a channel's handler on the main thread.
                MainActor.assumeIsolated {
                    switch call.method {
                    case "contentReady": BenchHost.shared.contentReady()
                    case "begin": BenchHost.shared.begin(call.arguments as? String ?? "")
                    case "changed": BenchHost.shared.changed(call.arguments as? String ?? "")
                    default: break
                    }
                }
                result(nil)
            }
    }
}
