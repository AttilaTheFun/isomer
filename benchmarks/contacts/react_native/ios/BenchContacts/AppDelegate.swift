// The React Native apps' iOS app delegate: the bench host watches every
// window's touches from launch (benchmarks/README.md); the JavaScript side
// reaches it through the Bench module (host/ios/react_native).

import BenchHost
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    BenchHost.shared.install()
    return true
  }
}
