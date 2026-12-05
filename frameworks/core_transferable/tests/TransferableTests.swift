import CoreTransferable
import Foundation
import Testing
import UniformTypeIdentifiers

/// A dropped file as Visor's composer takes one: from its URL when there is
/// one, else from a received image file.
struct DroppedFile: Transferable, Equatable {
    var name: String
    var via: String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in DroppedFile(name: url.lastPathComponent, via: "proxy") })
        FileRepresentation(importedContentType: .image) { received in
            DroppedFile(name: received.file.lastPathComponent, via: "file")
        }
    }
}

/// Images alone, from their file.
struct ImageFile: Transferable, Equatable {
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in ImageFile(name: received.file.lastPathComponent) }
    }
}

/// Text, from its bytes.
struct Note: Transferable, Equatable {
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .plainText) { data in Note(text: String(decoding: data, as: UTF8.self)) }
    }
}

@Suite struct TransferableTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("transferable-\(UUID().uuidString)")

    func file(_ name: String, _ text: String = "bytes") throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aProxyFromTheURLComesFirst() async throws {
        let item = try await _transferredItem(DroppedFile.self, from: try file("shot.png"))
        #expect(item == DroppedFile(name: "shot.png", via: "proxy"))
    }

    @Test func aFileRepresentationTakesItsContentType() async throws {
        #expect(try await _transferredItem(ImageFile.self, from: try file("shot.png")) == ImageFile(name: "shot.png"))
        #expect(try await _transferredItem(ImageFile.self, from: try file("notes.txt")) == nil)
    }

    @Test func aDataRepresentationReadsTheBytes() async throws {
        #expect(try await _transferredItem(Note.self, from: try file("notes.txt", "hello")) == Note(text: "hello"))
    }

    @Test func urlDataAndStringAreMadeDirectly() async throws {
        let url = try file("a.txt", "abc")
        #expect(try await _transferredItem(URL.self, from: url) == url)
        #expect(try await _transferredItem(Data.self, from: url) == Data("abc".utf8))
        #expect(try await _transferredItem(String.self, from: url) == "abc")
    }

    @Test func typesConform() {
        #expect(UTType.png.conforms(to: .image))
        #expect(UTType.png.conforms(to: .data))
        #expect(!UTType.plainText.conforms(to: .image))
        #expect(UTType.jpeg.conforms(to: .jpeg))
    }
}
