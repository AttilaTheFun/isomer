// A navigation stack of long lists: the root is a list of 1000 rows, and each
// row pushes another such list, one level deeper, so a stack can be any
// number of levels deep. A pop must show the level under it as it was left:
// scrolled where it was, the row that was tapped where it was
// (NavigationLevels.swift keeps the levels under the top, on a host that
// keeps them). Each row is identified "row-<level>-<index>" and each level
// titled "Level <n>", for a driver to read; a row's own tap count, shown in
// it, is state a level kept keeps.

import SwiftUI

@main
struct NavLevelsProbeApp: App {
    var body: some Scene {
        WindowGroup {
            NavLevelsProbe()
        }
    }
}

/// A row's place: its level and its index.
struct NavLevelsRow: Hashable {
    let level: Int
    let index: Int
}

struct NavLevelsProbe: View {
    @State private var path: [NavLevelsRow] = []

    var body: some View {
        NavigationStack(path: $path) {
            NavLevelsList(level: 0)
                .navigationDestination(for: NavLevelsRow.self) { row in
                    NavLevelsList(level: row.level + 1)
                }
        }
    }
}

/// One level: its rows, each a link one level deeper.
struct NavLevelsList: View {
    let level: Int

    var body: some View {
        List(0..<1000, id: \.self) { index in
            NavigationLink(value: NavLevelsRow(level: level, index: index)) {
                NavLevelsRowView(level: level, index: index)
            }
            .accessibilityIdentifier("row-\(level)-\(index)")
        }
        .navigationTitle("Level \(level)")
    }
}

struct NavLevelsRowView: View {
    let level: Int
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Row \(index)").font(.system(size: 17, weight: .semibold))
            Text("Level \(level), row \(index) of 1000").font(.system(size: 14)).foregroundColor(.gray)
        }
    }
}
