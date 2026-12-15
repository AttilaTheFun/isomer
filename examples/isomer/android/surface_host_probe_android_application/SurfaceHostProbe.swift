// An app's own host view holding a SurfaceView (a map's, a video's) in a
// scene drawn by IsomerView, the self-drawing host (N22): the surface is
// filled with the colour the representable's value names and shows over the
// GL surface; a tap on it reaches SwiftUI through onValueChanged.

import Isomer
import SwiftUI

@main
struct SurfaceHostProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeRoot() }
    }
}

struct ProbeRoot: View {
    @State private var heard = "nothing"

    var body: some View {
        VStack(spacing: 16) {
            Text("surface host probe")
            SurfaceProbe(colour: "blue") { heard = $0 }
                .frame(width: 200, height: 200)
            Text("heard: \(heard)")
        }
        .padding()
    }
}

/// The host's SurfaceView (kind "probeSurface"), filled with `colour`.
struct SurfaceProbe: PlatformViewRepresentable {
    let colour: String
    let onChange: (String) -> Void

    var kind: String { "probeSurface" }
    var value: String { colour }
    func onValueChanged(_ value: String) { onChange(value) }
}
