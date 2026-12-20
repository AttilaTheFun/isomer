// The compiled+METAL iOS cell of the counter benchmark (benchmarks/history.md#ios):
// the SAME shared TapCounter.swift, compiled natively against the SwiftUI
// *reimplementation* core (this module — named "SwiftUI" so the shared source's
// `import SwiftUI` resolves here, exactly like the Android/wasm core modules),
// drawn by the self-drawing `MetalRenderer` through native Metal's
// backend. The iOS analogue of Android's compiled+GPU cell, and the compiled
// twin of tap_counter_metal_wasm_ios_application (same shell, no WasmKit: the
// core runs in-process, events and trees never cross a boundary).
//
// Entry: the app's `@main` (in TapCounter.swift, its own module) →
// `App.main()` → `Runtime.installApp` → `iso_process_host_run` (below) →
// `IOSMetalApp.run()` → UIApplicationMain (never returns) — the same
// owns-its-process pattern as the Windows/Linux hosts.
//
// UIKit only — this module IS the reimplementation, whose type names
// (View/Text/Color…) would clash with the real SwiftUI if it were imported.

import Metal
import MetalKit
import UIKit
public import IsomerSwiftUI

// The reimplementation core (this module) shims CGSize/CGRect/URL for
// non-Apple platforms; UIKit needs the real ones — qualify.
private typealias CFSize = CoreFoundation.CGSize
private typealias CFRect = CoreFoundation.CGRect

// MARK: - Process entry (called from App.main() through iso_process_host_run)

public enum IOSMetalApp {
    public static func run() {
        UIApplicationMain(
            CommandLine.argc, CommandLine.unsafeArgv, nil,
            NSStringFromClass(MetalCompiledAppDelegate.self))
    }
}

final class MetalCompiledAppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = CounterSceneDelegate.self
        return configuration
    }
}

final class CounterSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = MetalCompiledViewController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

// MARK: - Host services (measurement + rasterization on UIKit/CoreGraphics)

final class MetalServicesHost: HostBridge {
    static let lineHeight: CGFloat = 1.3

    private func font(size: Double, weight: Int) -> UIFont {
        let uiWeight: UIFont.Weight
        switch weight {
        case ..<350: uiWeight = .light
        case ..<450: uiWeight = .regular
        case ..<550: uiWeight = .medium
        case ..<650: uiWeight = .semibold
        default: uiWeight = .bold
        }
        return .systemFont(ofSize: size, weight: uiWeight)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: font(size: fontSize, weight: weight)]
        let bounds = CFSize(
            width: wrapWidth ?? Double.greatestFiniteMagnitude,
            height: Double.greatestFiniteMagnitude)
        let rect = (text as NSString).boundingRect(
            with: bounds, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        let lines = max(1.0, ((rect.height) / (fontSize * 1.2)).rounded())
        return CGSize(width: Double(ceil(rect.width)), height: lines * fontSize * Self.lineHeight)
    }

    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .loading }

    /// Rasterize MetalRenderer specs ([w u32][h u32][premultiplied RGBA8…]).
    func rasterize(_ spec: String) -> [UInt8] {
        guard let data = spec.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let kind = json["kind"] as? String
        else { return [] }
        let scale = CGFloat(UIScreen.main.scale)

        func pack(_ image: UIImage) -> [UInt8] {
            guard let cg = image.cgImage else { return [] }
            let width = cg.width
            let height = cg.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let context = CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(cg, in: CFRect(x: 0, y: 0, width: Double(width), height: Double(height)))
            var out = [UInt8]()
            out.reserveCapacity(8 + pixels.count)
            for value in [UInt32(width), UInt32(height)] {
                out.append(UInt8(value & 0xFF))
                out.append(UInt8((value >> 8) & 0xFF))
                out.append(UInt8((value >> 16) & 0xFF))
                out.append(UInt8((value >> 24) & 0xFF))
            }
            out.append(contentsOf: pixels)
            return out
        }

        func color(_ r: Any?, _ g: Any?, _ b: Any?, _ a: Any?) -> UIColor {
            UIColor(
                red: CGFloat((r as? Double) ?? 0), green: CGFloat((g as? Double) ?? 0),
                blue: CGFloat((b as? Double) ?? 0), alpha: CGFloat((a as? Double) ?? 1))
        }

        switch kind {
        case "text":
            let text = json["text"] as? String ?? ""
            let size = json["size"] as? Double ?? 17
            let weight = json["weight"] as? Int ?? 400
            let wrap = json["wrap"] as? Double ?? 0
            let textColor = color(json["r"], json["g"], json["b"], json["a"])
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font(size: size, weight: weight), .foregroundColor: textColor,
            ]
            let bounds = CFSize(
                width: wrap > 0 ? wrap + 1 : Double.greatestFiniteMagnitude,
                height: Double.greatestFiniteMagnitude)
            let rect = (text as NSString).boundingRect(
                with: bounds, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
            let sizePts = CFSize(width: ceil(rect.width) + 1, height: ceil(rect.height))
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            let renderer = UIGraphicsImageRenderer(size: sizePts, format: format)
            let image = renderer.image { _ in
                (text as NSString).draw(
                    with: CFRect(origin: .zero, size: sizePts),
                    options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
            }
            return pack(image)
        case "gradient", "shadow":
            let w = json["w"] as? Double ?? 1
            let h = json["h"] as? Double ?? 1
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            let sizePts = CFSize(width: max(w, 1), height: max(h, 1))
            let renderer = UIGraphicsImageRenderer(size: sizePts, format: format)
            let fill = color(json["r"], json["g"], json["b"], json["a"])
            let image = renderer.image { ctx in
                fill.setFill()
                ctx.fill(CFRect(origin: .zero, size: sizePts))
            }
            return pack(image)
        default:
            return []
        }
    }

    func syncHostViews(_ viewsJSON: String) {}
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
    func endTextInput() {}

    func scheduleRender() {
        MainActor.assumeIsolated { MetalCompiledViewController.shared?.scheduleRender() }
    }

    func now() -> Double { Foundation.Date().timeIntervalSince1970 }

    func log(_ message: String) { NSLog("%@", message) }
}

// MARK: - Tree capture (bench needs the frame's tree; render is pass-through)

final class CapturingRenderer: TreeRenderer {
    let inner: MetalRenderer
    var lastTree: RenderNode?

    init(inner: MetalRenderer) {
        self.inner = inner
    }

    var supportedModes: Set<IntegrationMode> { inner.supportedModes }

    func render(tree: RenderNode) {
        lastTree = tree
        inner.render(tree: tree)
    }
}

// MARK: - View controller (surface + input + render loop + bench)

@MainActor
final class MetalCompiledViewController: UIViewController {
    static var shared: MetalCompiledViewController?

    private var surfaceView: MetalKitSurfaceView?
    private var renderer: CapturingRenderer?
    private var accessibleButton: UIAccessibilityElement?
    private var started = false

    // Bench mode: twin of the wasm Metal cell's manual-draw harness — startup
    // = process init -> end of the first manually driven draw containing the
    // content (encode + command buffer commit: handed to the GPU); tap =
    // trigger receipt -> end of the manual draw that drew the update. No
    // display-link pacing in the metric.
    private let bench = ProcessInfo.processInfo.arguments.contains("-bench")
        || ProcessInfo.processInfo.environment["ISO_BENCH"] == "1"
    private var benchStartupMs: Double = -1
    private var benchTaps: [Double] = []
    private var benchLastLabel = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.shared = self
        view.backgroundColor = .white
        // Benchmark runs are unattended: a locked screen starves the Metal
        // layer of drawables and stalls the whole cell.
        UIApplication.shared.isIdleTimerDisabled = true

        guard let surface = MetalKitSurface() else { return }
        let gpuRenderer = MetalRenderer(services: MetalServicesHost(), surface: surface)
        let renderer = CapturingRenderer(inner: gpuRenderer)
        Renderer.bind(renderer)
        self.renderer = renderer

        let surfaceView = MetalKitSurfaceView(surface: surface)
        surfaceView.onDraw = { [weak self] in
            self?.drawFrame()
        }
        view.addSubview(surfaceView)
        self.surfaceView = surfaceView
        if bench {
            // Explicit-draw mode: ONLY the harness's manual draw() calls
            // render. A concurrent setNeedsDisplay-paced draw would present
            // the same drawable twice (CAMetalLayerDrawable is single-use).
            surfaceView.isPaused = true
            surfaceView.enableSetNeedsDisplay = false
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let surfaceView else { return }
        // The manual draw benchmark historically renders the full window.
        // The interactive comparison matches SwiftUI and the direct counter.
        surfaceView.frame = bench ? view.bounds : view.safeAreaLayoutGuide.layoutFrame
        let size = surfaceView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        guard !started else {
            Runtime.shared.resize(width: Double(size.width), height: Double(size.height))
            return
        }
        started = true
        // The app itself was installed by @main before UIApplicationMain ran;
        // starting the runtime against the self-drawing renderer boots the
        // first frame.
        guard let renderer else { return }
        Runtime.shared.start(
            host: renderer.inner, width: Double(size.width), height: Double(size.height))
        scheduleRender()
        if bench { benchStart() }
    }

    func scheduleRender() {
        surfaceView?.setNeedsDisplay()
    }

    private func drawFrame() {
        guard let renderer else { return }
        Runtime.shared.renderFrame()
        // The cross-framework harness resolves the button once, then taps
        // that point through the real event path for every sample.
        if !bench, let surfaceView, let tree = renderer.lastTree,
           let frame = findFrame(tree, text: "Tap me") {
            let button = accessibleButton ?? UIAccessibilityElement(accessibilityContainer: surfaceView)
            if accessibleButton == nil {
                button.accessibilityLabel = "Tap me"
                button.accessibilityTraits = .button
                surfaceView.isAccessibilityElement = false
                surfaceView.accessibilityElements = [button]
                accessibleButton = button
            }
            button.accessibilityFrameInContainerSpace = frame
        }
    }

    // MARK: Touch → runtime (hit-tests the drawn tree's tap regions)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, kind: 0)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, kind: 2)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, kind: 1)
    }

    private func forward(_ touches: Set<UITouch>, kind: Int) {
        guard let touch = touches.first, let surfaceView else { return }
        let point = touch.location(in: surfaceView)
        Runtime.shared.pointerEvent(kind: kind, x: Double(point.x), y: Double(point.y))
        scheduleRender()
    }

    // MARK: Bench (manual-draw anchors; twin of the wasm Metal cell's)

    private func benchStart() {
        // A fresh run must never be confused with a previous launch's file.
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("bench.json"))
        }
        // The app installed + runtime started synchronously above: one manual
        // draw = the first content frame, committed when draw() returns.
        surfaceView?.draw()
        if let tree = renderer?.lastTree, findText(tree, prefix: "Tap me") != nil {
            benchStartupMs = Self.msSinceProcessStart()
            benchLastLabel = findText(tree, prefix: "Tapped") ?? ""
            NSLog("[bench] content draw committed sinceStart=%.0fms", benchStartupMs)
            benchScheduleTap(after: 1.0)
        } else {
            DispatchQueue.main.async { [weak self] in self?.benchStart() }
        }
    }

    private func benchScheduleTap(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.benchTap()
        }
    }

    private func benchTap() {
        guard benchTaps.count < 15,
              let tree = renderer?.lastTree,
              let frame = findFrame(tree, text: "Tap me")
        else { return }
        let t0 = CACurrentMediaTime()
        // The full tap path, synchronously: pointer event -> state mutation ->
        // manual draw (body rebuild + layout + encode + command buffer commit).
        Runtime.shared.pointerEvent(kind: 0, x: frame.midX, y: frame.midY)
        Runtime.shared.pointerEvent(kind: 1, x: frame.midX, y: frame.midY)
        surfaceView?.draw()
        let label = renderer?.lastTree.flatMap { findText($0, prefix: "Tapped") } ?? ""
        if label != benchLastLabel {
            let ms = (CACurrentMediaTime() - t0) * 1000
            benchTaps.append(ms)
            benchLastLabel = label
            NSLog("[bench] tap #%d %.2fms (to draw-commit)", benchTaps.count, ms)
        } else {
            NSLog("[bench] tap missed (no label change after draw)")
        }
        if benchTaps.count >= 15 {
            benchFinish()
        } else {
            benchScheduleTap(after: 0.25 + Double.random(in: 0...0.05))
        }
    }

    private func benchFinish() {
        let sorted = benchTaps.sorted()
        let payload: [String: Any] = [
            "run": ProcessInfo.processInfo.environment["ISO_BENCH_RUN"] ?? "",
            "startupMs": benchStartupMs,
            "taps": benchTaps.map { (($0 * 100).rounded()) / 100 },
            "tapMedianMs": sorted.isEmpty ? -1 : ((sorted[sorted.count / 2] * 100).rounded()) / 100,
            "tapMeanMs": benchTaps.isEmpty ? -1 :
                (((benchTaps.reduce(0, +) / Double(benchTaps.count)) * 100).rounded()) / 100,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]),
           let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? data.write(to: dir.appendingPathComponent("bench.json"))
            NSLog("[bench] done: %@", String(data: data, encoding: .utf8) ?? "")
        }
    }

    private func findText(_ node: RenderNode, prefix: String) -> String? {
        if case .text(let string) = node.kind, string.hasPrefix(prefix) { return string }
        for child in node.children {
            if let found = findText(child, prefix: prefix) { return found }
        }
        return nil
    }

    private func findFrame(_ node: RenderNode, text: String) -> CGRect? {
        if case .text(let string) = node.kind, string == text { return node.frame }
        for child in node.children {
            if let found = findFrame(child, text: text) { return found }
        }
        return nil
    }

    private static func msSinceProcessStart() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return -1 }
        let start = info.kp_proc.p_starttime
        let startSec = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        // Foundation's Date, NOT the core module's calendar shim.
        return (Foundation.Date().timeIntervalSince1970 - startSec) * 1000
    }
}

/// The compiled Metal cell's host's process (shared/swift_ui_core/App.swift): UIApplicationMain, which never returns.
@_silgen_name("iso_process_host_run")
func _isoMetalCellProcessHostRun() {
    MainActor.assumeIsolated { IOSMetalApp.run() }
}
