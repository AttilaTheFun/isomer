import SwiftUI

// A split view whose detail is a stack that stays while its root changes from
// a view without a bar ("Nothing selected") to one with a title and a toolbar
// (isomer#741: the first selection's title showed, its view didn't).
// tools/ci/hosted_android_test.sh taps "Row 1" on a wide screen and looks for
// "Chat 1": it takes a real Android, as apksim drew it right all along.
//
// By hand: "Push", then "Change and pop", which changes the stack's root in
// the same update that brings it back; and "Close".

@main
struct SplitPaneProbeApp: App {
    var body: some Scene { WindowGroup { SplitPaneProbe() } }
}

struct SplitPaneProbe: View {
    @State private var selection: Int?
    @State private var path: [String] = []
    @State private var changed = 0

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(1..<4, id: \.self) { Text("Row \($0)").tag($0) }
                Button("Close") { selection = nil }
                Button("Push") { path = ["page"] }
            }
            .navigationTitle("Rows")
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    if let selection {
                        VStack { Text("Chat \(selection)"); Text("Changed \(changed)") }
                            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Info") {} } }
                            .navigationTitle("Title \(selection)")
                            .toolbarTitleDisplayMode(.inline)
                            .id(selection)
                    } else {
                        Text("Nothing selected \(changed)")
                    }
                }
                .navigationSplitViewColumnWidth(min: 320, ideal: 720)
                .navigationDestination(for: String.self) { name in
                    Button("Change and pop") {
                        changed += 1
                        path = []
                    }
                    .navigationTitle(name)
                    .toolbarTitleDisplayMode(.inline)
                }
            }
        }
    }
}
