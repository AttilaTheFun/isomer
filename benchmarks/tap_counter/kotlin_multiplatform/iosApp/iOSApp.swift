// The iPhone app: the bench host (BenchHost.swift, the file every
// framework's app links) watches every window's touches from launch, and the
// shared app (the Kotlin framework Shared) is the window's root.

import Shared
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BenchHost.shared.install()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = MainViewControllerKt.MainViewController(bench: IOSBench())
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

/// The shared app's calls, to the bench host (on the main thread, where
/// Compose runs).
final class IOSBench: NSObject, Bench {
    func contentReady() { MainActor.assumeIsolated { BenchHost.shared.contentReady() } }
    func begin(kind: String) { MainActor.assumeIsolated { BenchHost.shared.begin(kind) } }
    func changed(kind: String) { MainActor.assumeIsolated { BenchHost.shared.changed(kind) } }
}
