import AppKit
import ImageIO
import IsomerTree
import Testing
import UniformTypeIdentifiers

/// A picture of 40 by 20 pixels is 40 by 20 points on a Mac too, whatever dots
/// an inch its file names (as SwiftUI's `AsyncImage` has it, macOS 27.0.1).
@Test(arguments: [72, 144, 300]) @MainActor
func pictureSizeIsItsPixels(dpi: Int) throws {
    let context = try #require(CGContext(
        data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let file = NSMutableData()
    let out = try #require(CGImageDestinationCreateWithData(file, UTType.png.identifier as CFString, 1, nil))
    let dots = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
    CGImageDestinationAddImage(out, try #require(context.makeImage()), dots)
    #expect(CGImageDestinationFinalize(out))
    let image = try #require(NSImage(data: file as Data))
    #expect(abs(image.size.width - 40 * 72 / CGFloat(dpi)) < 0.1, "the file's dots count for AppKit")
    #expect(sizedByPixels(image, perPoint: 1).size == NSSize(width: 40, height: 20))
    #expect(sizedByPixels(image, perPoint: 2).size == NSSize(width: 20, height: 10))
}
