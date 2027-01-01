// Twenty pictures decoded with ImageIO, shown two at a time, then none.

import Foundation
import ImageIO
import SwiftUI

@main
struct PicturesApp: App {
    var body: some Scene {
        WindowGroup { PicturesView() }
    }
}

private struct PicturesView: View {
    @State private var shown: [CGImage] = []
    // 4 x 4 pixels of one colour.
    private let blue = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAGklEQVR4AWMUTHv9nwEJMDGgASYGNMDEgAYAm34CaRAkAtoAAAAASUVORK5CYII="

    var body: some View {
        HStack {
            Text("\(shown.count) pictures")
            ForEach(shown.indices, id: \.self) { index in
                Image(decorative: shown[index], scale: 1).resizable().frame(width: 40, height: 40)
            }
        }
        .task {
            for _ in 0..<10 {
                shown = [picture(), picture()].compactMap(\.self)
                try? await Task.sleep(for: .milliseconds(100))
            }
            shown = []
        }
    }

    private func picture() -> CGImage? {
        guard let bytes = Data(base64Encoded: blue), let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
