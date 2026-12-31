@_extern(c) func sm_decode_rgba(
    _ bytes: UnsafePointer<UInt8>, _ count: Int32, _ width: UnsafeMutablePointer<Int32>, _ height: UnsafeMutablePointer<Int32>
) -> UnsafeMutablePointer<UInt8>?
@_extern(c) func sm_free_rgba(_ pixels: UnsafeMutablePointer<UInt8>)

package struct Picture {
    package let width, height: Int
    /// Red, green, blue and alpha, rows from the top.
    package let rgba: [UInt8]

    package init(width: Int, height: Int, rgba: [UInt8]) {
        precondition(rgba.count == width * height * 4)
        (self.width, self.height, self.rgba) = (width, height, rgba)
    }

    /// Nil for what is no PNG.
    package init?(png: [UInt8]) {
        var width: Int32 = 0, height: Int32 = 0
        guard let pixels = png.withUnsafeBufferPointer({ bytes in
            bytes.baseAddress.flatMap { sm_decode_rgba($0, Int32(bytes.count), &width, &height) }
        }) else { return nil }
        defer { sm_free_rgba(pixels) }
        let count = Int(width) * Int(height) * 4
        self.init(width: Int(width), height: Int(height), rgba: Array(UnsafeBufferPointer(start: pixels, count: count)))
    }
}

extension Picture {
    /// One flat colour between the status bar and the Home indicator: an app
    /// that hasn't drawn yet, or never does. No story looks like that; one
    /// that should would need a list of its own.
    package var showsNothing: Bool {
        let rows = height / 10..<height - height / 10
        return rgba.withUnsafeBufferPointer { rgba in
            (0..<3).allSatisfy { channel in
                var least: UInt8 = 255, most: UInt8 = 0
                for at in stride(from: rows.lowerBound * width * 4 + channel, to: rows.upperBound * width * 4, by: 4) {
                    least = min(least, rgba[at])
                    most = max(most, rgba[at])
                }
                return Int(most) - Int(least) <= 40
            }
        }
    }
}

/// How far two pictures of one size are apart.
package struct Difference: Equatable, CustomStringConvertible {
    /// Pixels with a channel off by more than `Difference.tolerance`.
    package var pixels = 0
    /// The most any channel is off, of 255.
    package var most = 0
    /// Where those pixels are: from (left, top) to (right, bottom), both in it.
    package var box: (left: Int, top: Int, right: Int, bottom: Int)?

    /// Two launches of Apple's own app are one level apart in some pixels
    /// (the glass buttons); a gradient is drawn up to three apart.
    package static let tolerance = 3

    package init() {}

    /// Nil when their sizes differ.
    package init?(_ a: Picture, _ b: Picture) {
        guard a.width == b.width, a.height == b.height else { return nil }
        a.rgba.withUnsafeBufferPointer { a_ in
            b.rgba.withUnsafeBufferPointer { b_ in
                for y in 0..<a.height {
                    for x in 0..<a.width {
                        let at = (y * a.width + x) * 4
                        var off = 0
                        for channel in at..<at + 3 { off = max(off, abs(Int(a_[channel]) - Int(b_[channel]))) }
                        most = max(most, off)
                        guard off > Self.tolerance else { continue }
                        pixels += 1
                        let was = box ?? (x, y, x, y)
                        box = (min(was.left, x), was.top, max(was.right, x), y)
                    }
                }
            }
        }
    }

    package static func == (a: Self, b: Self) -> Bool {
        a.pixels == b.pixels && a.most == b.most && a.description == b.description
    }

    package var description: String {
        guard let box else { return "no pixel differs" }
        return "\(pixels) pixels differ, by up to \(most) of 255, within (\(box.left), \(box.top)) to (\(box.right), \(box.bottom))"
    }
}
