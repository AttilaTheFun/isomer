#if os(iOS) || os(macOS)
// Measured against SwiftUI on an iPhone 17 simulator, iOS 27.2 at 3x.
// Recheck the segmented picker and enabled/disabled button fixtures together
// when updating the reference OS. macOS also runs the glyph arithmetic tests.
package enum SwiftUIControlCalibration {
    // Segmented titles keep their advances while the optical grade changes.
    package static func segmentVariation(weight: Int) -> [Int: Int] {
        [0x47524144: weight >= 500 ? 448 : 466] // GRAD
    }

    // Points, except for the stretchable center which spans two source pixels.
    package static let segmentHeight = 32.0
    package static let tileWidth = 51.0
    package static let tileHeight = segmentHeight + 1
    package static let tileRadius = segmentHeight / 2
    package static let stretchPixels = 2.0

    // A live mask uses half-precision ink and a separate byte of opacity.
    package static func maskAlpha(_ opacity: Double) -> UInt8 {
        UInt8((min(1, max(0, opacity)) * 255).rounded(.toNearestOrEven))
    }

    package static func ink(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        #if arch(arm64)
        SIMD3<Double>(SIMD3<Float16>(rgb))
        #else
        rgb
        #endif
    }

    #if arch(arm64)
    package static func fadedCoverage(_ coverage: Float, fade: Float) -> Float {
        fade == 1 ? coverage : Float(Float16(coverage * fade))
    }
    #endif

    // In the Metal pass the premultiplied tint and group opacity round
    // independently before multiplication, then the product rounds again.
    package static func coverageInk(_ color: HostColor, opacity: Double) -> SIMD4<Float> {
        let premultiplied = SIMD4(color.red, color.green, color.blue, 1) * min(1, max(0, color.opacity))
        let group = (min(1, max(0, opacity)) * 255).rounded() / 255
        #if arch(arm64)
        return SIMD4<Float>(SIMD4<Float16>(premultiplied) * Float16(group))
        #else
        return SIMD4<Float>(premultiplied * group)
        #endif
    }
}
#endif
