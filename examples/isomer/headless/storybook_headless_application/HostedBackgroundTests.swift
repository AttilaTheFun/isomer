import IsomerSwiftUI
import IsomerTree
import IsomerWire
import SwiftUI
import Testing
import UIKit

extension StorybookHeadlessTests {
    /// Compare the system's own backgrounds with the same fills on the wire.
    /// A window supplies a real container safe area and a backdrop for materials.
    @MainActor
    @Suite struct Backgrounds {
        @Test func fills() async throws {
            for edges: Edge.Set? in [nil, .top, .bottom, [.leading, .trailing], []] {
                var node = box()
                if let edges { node.params = [param("bgEdges", String(edges.rawValue))] }
                node.bg.r = 1
                node.bg.a = 1
                try await same(node, styled(Color.red, edges))

                node.clearBg()
                node.gradient = #"{"kind":"linear","stops":[{"l":0,"c":[1,0,0,1]},{"l":1,"c":[1,1,0,1]}]}"#
                let paint = LinearGradient(colors: [Color(red: 1, green: 0, blue: 0), Color(red: 1, green: 1, blue: 0)],
                                           startPoint: .top, endPoint: .bottom)
                try await same(node, styled(paint, edges))

                // TreeEncoder also keeps a material as a background layer.
                node.gradient = #"{"material":"thick"}"#
                var layer = Wire_Node()
                layer.kind = .gradient
                layer.gradient = node.gradient
                layer.params = [param("layer", "background")]
                node.ch.insert(layer, at: 0)
                try await same(node, styled(Material.thick, edges))
            }
        }

        private struct EnabledProbe: View {
            @Environment(\.isEnabled) private var enabled
            let report: (Bool) -> Void
            var body: some View {
                Color.red.frame(width: 28, height: 28).onAppear { report(enabled) }
            }
        }

        private struct LabelOnly: ButtonStyle {
            func makeBody(configuration: Configuration) -> some View { configuration.label }
        }

        @Test func styledToggleLabelEnabled() async throws {
            for disabled in [false, true] {
                var sdk: Bool?
                let control = Toggle(isOn: .constant(true)) {
                    EnabledProbe { sdk = $0 }
                }
                .toggleStyle(.button)
                .buttonStyle(LabelOnly())
                .disabled(disabled)
                _ = try await coverage(control)
                let expected = try #require(sdk as Bool?)
                #expect(expected == !disabled)
                for custom in [false, true] {
                    var observed: Bool?
                    BridgedViewRegistry.shared.register("toggleEnabledProbe") { _, _, _ in
                        AnyView(EnabledProbe { observed = $0 })
                    }
                    var label = Wire_Node()
                    label.kind = .hostView
                    label.view = "bridge:toggleEnabledProbe"
                    var owner = Wire_Node()
                    owner.kind = .box
                    owner.tap = "activate"
                    owner.params = [param("buttonToggle", "1")]
                    if disabled { owner.params.append(param("disabled", "1")) }
                    if custom {
                        owner.params.append(param("pressable", "1"))
                    } else {
                        owner.params += [param("button", "borderedProminent"), param("toggleButtonStyle", "plain")]
                    }
                    owner.ch = [label]
                    let root = try tree(owner)
                    _ = try await coverage(IsomerTreeView(root: root, send: { _, _ in }))
                    let actual = try #require(observed as Bool?)
                    #expect(actual == expected, "custom \(custom), disabled \(disabled)")
                }
            }
        }

        @Test func views() async throws {
            // A Color built as a view collapses into a plain fill with no edges.
            var node = box()
            node.bg.r = 1
            node.bg.a = 1
            node.params = [param("bgEdges", "0")]
            try await same(node, Color.clear.background { Color.red })
            node.radius = 12
            node.params = [param("radiusOf", "bg")]
            try await same(node, Color.clear.background(RoundedRectangle(cornerRadius: 12).fill(Color.red)))

            // A nested view keeps its own edges, independent of the box.
            var layer = box()
            layer.bg.r = 1
            layer.bg.a = 1
            layer.params = [param("layer", "background"), param("bgEdges", "0")]
            node = box()
            node.ch.insert(layer, at: 0)
            let view = ZStack { Color.red }
            try await same(node, Color.clear.background { view })
            node.ch[0].params += [param("safeArea", "ignore"), param("safeEdges", "1")]
            try await same(node, Color.clear.background { view.ignoresSafeArea(edges: .top) })
            node.ch[0].params[3] = param("safeEdges", "0")
            try await same(node, Color.clear.background { view.ignoresSafeArea(.keyboard) })
        }

        @ViewBuilder private func styled(_ style: some ShapeStyle, _ edges: Edge.Set?) -> some View {
            if let edges { Color.clear.background(style, ignoresSafeAreaEdges: edges) }
            else { Color.clear.background(style) }
        }

        private func box() -> Wire_Node {
            var node = Wire_Node()
            node.kind = .box
            node.expandW = true
            node.expandH = true
            var clear = Wire_Node()
            clear.kind = .shape
            clear.fill.a = 0
            node.ch = [clear]
            return node
        }

        private func param(_ key: String, _ value: String) -> Wire_KV {
            var pair = Wire_KV()
            pair.key = key
            pair.value = value
            return pair
        }

        private func tree(_ node: Wire_Node) throws -> PatchedNode {
            var op = Wire_PatchOp()
            op.path = ""
            op.node = node
            var patch = Wire_Patch()
            patch.ops = [op]
            return try #require(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))
        }

        private func same(_ node: Wire_Node, _ apple: some View, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let root = try tree(node)
            let expected = try await coverage(apple)
            let actual = try await coverage(IsomerTreeView(root: root, send: { _, _ in }))
            #expect(actual == expected, sourceLocation: sourceLocation)
        }

        // Sample the four margins and a positive control in the middle.
        // The backdrop is opaque blue. Every test fill adds red.
        private func coverage(_ view: some View) async throws -> [Bool] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            let parent = UIViewController()
            parent.view.backgroundColor = .blue
            window.rootViewController = parent
            window.isHidden = false
            let host = UIHostingController(rootView: view)
            host.overrideUserInterfaceStyle = .light
            host.view.backgroundColor = .clear
            parent.addChild(host)
            host.view.frame = CGRect(x: 60, y: 160, width: 120, height: 120)
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            let insets = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
            host.additionalSafeAreaInsets = insets
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            try #require(host.view.safeAreaInsets == insets)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let picture = UIGraphicsImageRenderer(size: host.view.bounds.size, format: format).image { _ in
                window.drawHierarchy(in: window.bounds.offsetBy(dx: -60, dy: -160), afterScreenUpdates: true)
            }
            let image = try #require(picture.cgImage)
            var pixels = [UInt8](repeating: 0, count: 120 * 120 * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(data: bytes.baseAddress, width: 120, height: 120,
                    bitsPerComponent: 8, bytesPerRow: 480, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 120))
            }
            func painted(_ x: Int, _ y: Int) -> Bool { pixels[4 * (120 * y + x)] != 0 }
            try #require(painted(60, 60))
            return [painted(60, 10), painted(10, 60), painted(60, 110), painted(110, 60)]
        }
    }
}
