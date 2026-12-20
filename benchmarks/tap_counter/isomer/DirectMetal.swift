// The tap counter without a UI framework's layout or rendering pass.
// UIKit supplies the window, accessibility and font rasters. Metal draws
// two text quads and a rounded box directly into the current drawable.
import BenchHost
import MetalKit
import UIKit

private let source = """
#include <metal_stdlib>
using namespace metal;
struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex counterVertex(uint id [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
    float2 uv = float2(id & 1, id >> 1);
    return { float4(rect.xy + uv * rect.zw, 0, 1), uv };
}
fragment float4 paint(Vertex v [[stage_in]], texture2d<float> text [[texture(0)]],
                      constant float4 &box [[buffer(0)]]) {
    constexpr sampler linearFilter(filter::linear, address::clamp_to_edge);
    if (box.z == 0) return text.sample(linearFilter, v.uv);
    float2 q = abs((v.uv - 0.5) * box.xy) - box.xy * 0.5 + box.z;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - box.z;
    float coverage = saturate(0.5 - d * box.w);
    return float4(0.35, 0.34, 0.84, 1.0) * coverage;
}
"""

@main
final class DirectMetalApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        BenchHost.shared.install()
        application.isIdleTimerDisabled = true
        return true
    }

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
        window.rootViewController = CounterController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

// Give both Metal counters the same drawable area as the SwiftUI content.
private final class CounterController: UIViewController {
    private let counter = CounterView(frame: .zero, device: MTLCreateSystemDefaultDevice())

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        view.addSubview(counter)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        counter.frame = view.safeAreaLayoutGuide.layoutFrame
    }
}

private final class CounterView: MTKView {
    private var queue: (any MTLCommandQueue)!
    private var pipeline: (any MTLRenderPipelineState)!
    private lazy var loader = MTKTextureLoader(device: device!)
    private var count = 0
    private var button = CGRect.zero
    private var label: (any MTLTexture)?
    private var title: (any MTLTexture)?
    private var rasterScale: CGFloat = 0
    private var ready = false
    private lazy var tapTarget = UIAccessibilityElement(accessibilityContainer: self)

    override init(frame: CGRect, device: (any MTLDevice)?) {
        super.init(frame: frame, device: device)
        guard let device, let commands = device.makeCommandQueue() else { fatalError("Metal unavailable") }
        queue = commands
        isAccessibilityElement = false
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        let descriptor = MTLRenderPipelineDescriptor()
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            descriptor.vertexFunction = library.makeFunction(name: "counterVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "paint")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = colorPixelFormat
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch { fatalError("Counter pipeline: \(error)") }
        isPaused = true
        enableSetNeedsDisplay = true
        tapTarget.accessibilityLabel = "Tap me"
        tapTarget.accessibilityTraits = .button
        accessibilityElements = [tapTarget]
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard button.contains(gesture.location(in: self)) else { return }
        count += 1
        label = nil
        BenchHost.shared.changed("tap")
        setNeedsDisplay()
    }

    private func raster(_ string: String, font: UIFont, color: UIColor) -> any MTLTexture {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let text = string as NSString
        let size = text.size(withAttributes: attributes)
        let format = UIGraphicsImageRendererFormat()
        format.scale = rasterScale
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: CGSize(width: ceil(size.width), height: ceil(size.height)),
                                            format: format).image { _ in
            text.draw(at: .zero, withAttributes: attributes)
        }
        guard let cg = image.cgImage else { fatalError("No text raster") }
        do {
            return try loader.newTexture(cgImage: cg, options: [
                .SRGB: false, .origin: MTKTextureLoader.Origin.topLeft.rawValue,
            ])
        } catch { fatalError("Counter text upload: \(error)") }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0, let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable, let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let scale = CGFloat(drawable.texture.width) / bounds.width
        if rasterScale != scale { rasterScale = scale; title = nil; label = nil }
        if title == nil { title = raster("Tap me", font: .systemFont(ofSize: 17, weight: .semibold), color: .white) }
        if label == nil {
            label = raster("Tapped \(count) time\(count == 1 ? "" : "s")", font: .systemFont(ofSize: 20), color: .gray)
        }
        let label = self.label!, title = self.title!
        let area = bounds
        let labelHeight = CGFloat(label.height) / scale
        let buttonHeight = CGFloat(title.height) / scale + 24
        let buttonWidth = CGFloat(title.width) / scale + 56
        let top = area.midY - (labelHeight + 24 + buttonHeight) / 2
        button = CGRect(x: area.midX - buttonWidth / 2, y: top + labelHeight + 24,
                        width: buttonWidth, height: buttonHeight)
        tapTarget.accessibilityFrameInContainerSpace = button
        encoder.setRenderPipelineState(pipeline)
        func draw(_ frame: CGRect, _ texture: any MTLTexture, radius: Float = 0) {
            var clip = SIMD4<Float>(Float(2 * frame.minX / bounds.width - 1),
                                    Float(1 - 2 * frame.minY / bounds.height),
                                    Float(2 * frame.width / bounds.width), Float(-2 * frame.height / bounds.height))
            var box = SIMD4<Float>(Float(frame.width), Float(frame.height), radius, Float(scale))
            encoder.setVertexBytes(&clip, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentBytes(&box, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        let width = CGFloat(label.width) / scale
        draw(CGRect(x: area.midX - width / 2, y: top, width: width, height: labelHeight), label)
        draw(button, title, radius: 10)
        draw(button.insetBy(dx: 28, dy: 12), title)
        encoder.endEncoding()
        if !ready { ready = true; BenchHost.shared.contentReady() }
        buffer.present(drawable)
        buffer.commit()
    }
}
