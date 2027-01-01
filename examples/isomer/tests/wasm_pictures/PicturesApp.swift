// A picture ImageIO decodes in a body, one or the other of two: the page
// //isomer/tests/wasm_pictures's test swaps.
import Foundation
import ImageIO
import SwiftUI

@main
struct PicturesApp: App {
    var body: some Scene {
        WindowGroup {
            SwatchView()
        }
    }
}

struct SwatchView: View {
    @State private var warm = false
    // 4 x 4 pixels of one colour.
    private let blue = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAGklEQVR4AWMUTHv9nwEJMDGgASYGNMDEgAYAm34CaRAkAtoAAAAASUVORK5CYII="
    private let orange = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAGklEQVR4AWP84C76nwEJMDGgASYGNMDEgAYAl4cCU9sbUMYAAAAASUVORK5CYII="

    var body: some View {
        VStack(spacing: 20) {
            if let bytes = Data(base64Encoded: warm ? orange : blue),
               let input = CGImageSourceCreateWithData(bytes as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(input, 0, nil) {
                Image(decorative: image, scale: 1).resizable().frame(width: 160, height: 160)
            } else {
                Text("No picture")
            }
            Button("Swap") { warm.toggle() }
        }
    }
}
