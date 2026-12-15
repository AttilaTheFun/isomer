// The iPhone app: the bench host (BenchHost.swift, the file every
// framework's app links) watches every window's touches from launch, and the
// shared app (the Kotlin framework Shared) is the window's root, reading
// the canned database from the app's bundle.

import Shared
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BenchHost.shared.install()
        return true
    }
}

/// The app's window, in its scene (iOS 27 wants every app on scenes).
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        guard let database = Bundle.main.path(forResource: "contacts", ofType: "sqlite") else {
            fatalError("contacts.sqlite is not in the app's bundle")
        }
        window.rootViewController = MainViewControllerKt.MainViewController(bench: IOSBench(), databasePath: database)
        window.makeKeyAndVisible()
        self.window = window
    }
}

/// The shared app's calls, to the bench host (on the main thread, where
/// Compose runs).
final class IOSBench: NSObject, Bench {
    func contentReady() { MainActor.assumeIsolated { BenchHost.shared.contentReady() } }
    func begin(kind: String) { MainActor.assumeIsolated { BenchHost.shared.begin(kind) } }
    func changed(kind: String) { MainActor.assumeIsolated { BenchHost.shared.changed(kind) } }
}
