// What an embedded SwiftUI scene keeps when its Android host rebuilds its
// view (N18, step 0): a @State counter, a navigation stack pushed deep, a
// long list's scroll position (each level's own: a screen replaced at the
// same depth starts at its top), and a host view (its creations counted by
// the host, shown inside it). The activity handles uiMode itself, as many
// apps do: the scheme line shows SwiftUI's colorScheme following the system
// all the same (N21). The host app (kotlin/) switches tabs with
// Fragment replace, as an app with its own navigation does. Its tabs A and
// B show scenes by key (N18, step 2): "detail" is a window group of its own,
// "other" the app's first again; each keeps its own count, depth and scroll.

import Isomer
import SwiftUI

@main
struct SceneKeepProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeRoot() }
        WindowGroup(id: "detail") { ProbeRoot(title: "detail scene") }
    }
}

struct ProbeRoot: View {
    var title = "first scene"
    @State private var count = 0
    @State private var path: [Int] = []
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                // A plain button outside the list (N19): no ripple, its
                // label dimmed while pressed.
                Button("plain \(count)") { count += 1 }
                    .buttonStyle(.plain)
                    .padding(12)
                Text(title)
                List {
                    Button("count \(count)") { count += 1 }
                    NavigationLink("push", value: 1)
                    Text("depth \(path.count)")
                    Text(colorScheme == .dark ? "scheme dark" : "scheme light")
                    ProbeHostView()
                        .frame(height: 60)
                    ForEach(0..<200, id: \.self) { row in
                        Text("row \(row)")
                    }
                }
            }
            .navigationDestination(for: Int.self) { level in
                // A screen of its own at each level: "replace" puts another
                // screen in its place at the same depth (a path set anew),
                // which starts at its own top, not at this one's scroll.
                List {
                    Text("level \(level)")
                    NavigationLink("deeper", value: level + 1)
                    Button("replace") { path[path.count - 1] = level + 100 }
                    ForEach(0..<100, id: \.self) { row in
                        Text("level \(level) row \(row)")
                    }
                }
            }
        }
    }
}

/// The host's view (kind "probeHost"): it shows how many times the host
/// has made it.
struct ProbeHostView: PlatformViewRepresentable {
    var kind: String { "probeHost" }
    var value: String { "" }
    func onValueChanged(_ value: String) {}
}
