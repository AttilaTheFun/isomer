import IsomerGPUTreeView
import IsomerSwiftUICore
import UIKit

@main
final class PackingApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = PackingScene.self
        return configuration
    }
}

final class PackingScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        let result = UILabel(frame: window.bounds)
        result.text = "Text packing"
        result.textAlignment = .center
        controller.view.addSubview(result)
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
        guard ProcessInfo.processInfo.arguments.contains("-compare-text-packing") else { return }
        Task { @MainActor in
            let app = UIApplication.shared
            let previous = app.isIdleTimerDisabled
            app.isIdleTimerDisabled = true
            defer { app.isIdleTimerDisabled = previous }

            // Keep each pair together. Rotate the workloads, and balance
            // which mode goes first over the twelve recorded pairs.
            let surface = TimedSurface(width: 375, height: 812, scale: scene.screen.scale)
            let cases = Workload.allCases
            var rows = ["pair,case,pack,scale,median_us,p95_us,max_us,submit_us,wait_us,runs,packed"]
            for pair in -1..<12 {
                let first = [false, true, true, false][(pair + 4) % 4]
                for offset in cases.indices {
                    let item = cases[(offset + pair + cases.count) % cases.count]
                    for pack in [first, !first] {
                        // Return to the main loop between runs, outside the measurement.
                        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                        let row = autoreleasepool { measure(item, pack: pack, surface: surface) }
                        if pair >= 0 { rows.append("\(pair)," + row) }
                    }
                }
            }
            result.accessibilityValue = rows.joined(separator: "\n")
            result.accessibilityIdentifier = "packing-results"
            result.text = "Finished"
        }
    }

    private func measure(_ item: Workload, pack: Bool, surface: TimedSurface) -> String {
        let root = Runtime()
        return Runtime.run(in: root) {
            let services = MetalRenderer.textServices(scale: surface.displayScale)
            let host = MetalRenderer(services: services, surface: surface, packText: pack)
            var runs = 0, packed = 0
            host.onTextRun = { inPage in
                runs += 1
                if inPage { packed += 1 }
            }
            Renderer.bind(host)
            root.installRootView { item.view() }
            Renderer.integrationMode = .app
            root.start(host: host, width: 375, height: 812)
            let x = item == .reflow ? 200.0 : 355.0
            let y = item == .reflow ? 130.0 : 620.0
            root.pointerEvent(kind: 0, x: x, y: y)
            var total = [UInt64](), submit = [UInt64](), wait = [UInt64]()
            for step in 0..<120 {
                autoreleasepool {
                    if step == 20 { runs = 0; packed = 0 }
                    let position = y + Double(step) * (item == .reflow ? 2.6 : -4)
                    let start = DispatchTime.now().uptimeNanoseconds
                    root.pointerEvent(kind: 2, x: x, y: position)
                    root.setNeedsRender()
                    root.renderFrame()
                    let end = DispatchTime.now().uptimeNanoseconds
                    guard step >= 20 else { return }
                    total.append((end - start) / 1000)
                    submit.append((surface.submitted - start) / 1000)
                    wait.append((surface.completed - surface.submitted) / 1000)
                }
            }
            total.sort()
            return "\(item.rawValue),\(pack ? 1 : 0),\(surface.displayScale),"
                + "\(total[50]),\(total[94]),\(total[99]),\(submit.sorted()[50]),\(wait.sorted()[50]),\(runs),\(packed)"
        }
    }
}
