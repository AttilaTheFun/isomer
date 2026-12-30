package import IsomerMetalDrawing
@testable import IsomerSwiftUICore
import Metal
import Foundation
import enum IsomerSwiftUI.ImageStatus
@testable import IsomerGPUTreeView
import XCTest

final class ImageURLTests: XCTestCase {
    // A single opaque red pixel.
    private var gif: Data {
        Data([
            71, 73, 70, 56, 57, 97, 1, 0, 1, 0, 128, 0, 0,
            255, 0, 0, 0, 0, 0, 44, 0, 0, 0, 0, 1, 0, 1, 0, 0,
            2, 2, 68, 1, 0, 59
        ])
    }

    @MainActor
    func testLocalGIFKeepsItsRasterKey() throws {
        let data = gif
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A space and a literal %20 catch both missing and double decoding.
        let url = folder.appendingPathComponent("steps with space %20.gif")
        try data.write(to: url)
        XCTAssertTrue(url.absoluteString.hasSuffix("steps%20with%20space%20%2520.gif"))
        let inline = "data:image/gif;base64," + data.base64EncodedString()
        for source in [url.path, url.absoluteString, inline] {
            let host = GPUTreeServicesHost()
            guard case .ready(let size) = host.imageInfo(source, isRemote: false) else {
                XCTFail("Expected a local image for \(source)")
                continue
            }
            XCTAssertEqual(size.width, 1)
            XCTAssertEqual(size.height, 1)
            let bytes = try JSONSerialization.data(withJSONObject: ["kind": "image", "source": source])
            let raster = host.rasterize(String(decoding: bytes, as: UTF8.self))
            XCTAssertEqual(raster, [1, 0, 0, 0, 1, 0, 0, 0, 255, 0, 0, 255])
        }
    }

    @MainActor
    func testLocalSVGIsNotARaster() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="96" height="72" viewBox="0 0 96 72">
          <rect width="32" height="72" fill="#ff0000"/>
          <rect x="32" width="32" height="72" fill="#00ff00"/>
          <rect x="64" width="32" height="72" fill="#0000ff"/>
        </svg>

        """
        let data = Data(svg.utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svg")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let host = GPUTreeServicesHost()
        for source in [file.absoluteString, "data:image/svg+xml;base64," + data.base64EncodedString()] {
            guard case .failed = host.imageInfo(source, isRemote: false) else {
                XCTFail("Unexpected raster for an SVG")
                continue
            }
            let spec = try JSONSerialization.data(withJSONObject: ["kind": "image", "source": source])
            XCTAssertTrue(host.rasterize(String(decoding: spec, as: UTF8.self)).isEmpty)
        }
    }

    @MainActor
    func testInvalidDataHasNoRaster() throws {
        let host = GPUTreeServicesHost()
        for source in ["data:image/gif;base64,YmFk", "data:image/gif;base64,!"] {
            guard case .failed = host.imageInfo(source, isRemote: false) else {
                XCTFail("Invalid local source should fail synchronously")
                continue
            }
            let bytes = try JSONSerialization.data(withJSONObject: ["kind": "image", "source": source])
            XCTAssertTrue(host.rasterize(String(decoding: bytes, as: UTF8.self)).isEmpty)
        }
    }

    @MainActor
    func testLocalGIFAtRoot() throws {
        try checkDrawing(framed: false)
    }

    @MainActor
    func testLocalGIFInFrame() throws {
        try checkDrawing(framed: true)
    }

    @MainActor
    private func checkDrawing(framed: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("steps with space %20.gif")
        try gif.write(to: file)
        let inline = try XCTUnwrap(URL(string: "data:image/gif;base64," + gif.base64EncodedString()))
        for url in [file, inline] {
            let surface = try XCTUnwrap(MetalKitSurface())
            let host = GPUTreeServicesHost()
            let renderer = MetalRenderer(services: host, surface: surface, componentStyle: .swiftUI)
            surface.displayScale = 3
            host.displayScale = { 3 }
            let runtime = Runtime()
            runtime.displayScale = 3
            let pixels = Runtime.run(in: runtime) {
                Renderer.bind(renderer)
                if framed {
                    runtime.installRootView { AsyncImage(url: url).frame(width: 24, height: 24) }
                } else {
                    runtime.installRootView { AsyncImage(url: url) }
                }
                Renderer.integrationMode = .app
                return surface.pipelines.renderOffscreen(width: 72, height: 72,
                    clear: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1)) { pass in
                    surface.currentPass = pass
                    defer { surface.currentPass = nil }
                    runtime.start(host: renderer, width: 24, height: 24)
                }
            }
            let red: [UInt8] = [255, 0, 0, 255]
            XCTAssertTrue(pixels == Array(repeating: red, count: 72 * 72).flatMap { $0 },
                          "Expected an opaque red GIF across the surface for \(url.scheme ?? "unknown")")
        }
    }
}
