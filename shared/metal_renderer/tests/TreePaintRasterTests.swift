import CoreGraphics
import Foundation
import XCTest

final class TreePaintRasterTests: XCTestCase {
    private func raster(_ spec: String, scale: Int = 1) throws -> (Int, Int) -> [UInt8] {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(spec.utf8)) as? [String: Any])
        let paint = TreePaintRaster(spec: json)
        let width = Int(paint.size.width) * scale, height = Int(paint.size.height) * scale
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        paint.draw(in: context, scale: CGFloat(scale))
        let pixels = Data(bytes: try XCTUnwrap(context.data), count: width * height * 4)
        return { x, y in
            let offset = (y * scale * width + x * scale) * 4
            return Array(pixels[offset..<(offset + 4)])
        }
    }

    func testOffCenterOrb() throws {
        let pixel = try raster(#"""
        {"kind":"gradient","w":40,"h":40,"radius":20,"gradient":{
            "kind":"radial","c":[0.35,0.3],"sr":0,"er":16,
            "stops":[{"c":[1,1,1,1],"l":0},{"c":[0,0,1,1],"l":1}]}}
        """#, scale: 2)
        XCTAssertEqual(pixel(0, 0), [0, 0, 0, 0])
        XCTAssertGreaterThan(pixel(14, 12)[0], 240)
        XCTAssertEqual(pixel(36, 20), [0, 0, 255, 255])
    }

    func testLinearStopsAndOpacity() throws {
        let pixel = try raster(#"""
        {"kind":"gradient","w":40,"h":12,"gradient":{"kind":"linear","p0":[0,0],"p1":[1,0],
            "stops":[{"c":[1,0,0,0.5],"l":0.25},{"c":[0,1,0,1],"l":0.75}]}}
        """#)
        XCTAssertEqual(Int(pixel(2, 6)[3]), 128, accuracy: 1)
        XCTAssertEqual(pixel(38, 6), [0, 255, 0, 255])
    }

    func testBlurredShadowIncludesMargin() throws {
        for scale in [1, 2] {
            let pixel = try raster(#"""
            {"kind":"shadow","w":40,"h":40,"corner":20,"blur":4,"r":0,"g":0,"b":1,"a":0.5}
            """#, scale: scale)
            XCTAssertEqual(pixel(0, 0)[3], 0)
            XCTAssertGreaterThan(pixel(7, 28)[3], 0)
            XCTAssertEqual(Int(pixel(28, 28)[2]), 128, accuracy: 2)
            XCTAssertEqual(Int(pixel(28, 28)[3]), 128, accuracy: 2)
        }
    }
}
