// CoreTransferable's `Transferable`, as far as SwiftUI's pickers and drops
// take it: a type a picker or a drop hands over, its bytes (`Data`), where
// they are (`URL`), its text, or a type of the app's own that says how it is
// made from those (its `transferRepresentation`: a `ProxyRepresentation`, a
// `FileRepresentation` or a `DataRepresentation`). Apple's SwiftUI
// re-exports CoreTransferable; Isomer's does too. Apple platforms use
// Apple's, but for a feature compiled against Isomer's frameworks there
// (apple/compiled), which has this one on every OS the app supports
// (Apple's needs iOS 16).
//
// The importing side only: what a drop or a picker makes from a file.
// Exporting (a drag out of the app, `ShareLink` of a type of the app's own)
// isn't here.

import Foundation
import UniformTypeIdentifiers

public protocol Transferable {
    /// How the type is made from what is transferred.
    associatedtype Representation: TransferRepresentation

    @TransferRepresentationBuilder<Self> static var transferRepresentation: Representation { get }
}

extension Data: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .data) { data in data }
    }
}

extension URL: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .data, shouldAttemptToOpenInPlace: true) { received in received.file }
    }
}

extension String: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .plainText) { data in String(decoding: data, as: UTF8.self) }
    }
}

/// No item: a share preview without an image or icon (`SharePreview<Never, Never>`).
extension Never: Transferable {
    public static var transferRepresentation: Never { fatalError("Never has no representation") }
}

// MARK: - Representations

/// One way a `Transferable` type is made from what is transferred.
public protocol TransferRepresentation<Item>: Sendable {
    associatedtype Item: Transferable
    /// The representation this one is made of (`Never` for the framework's own).
    associatedtype Body: TransferRepresentation

    @TransferRepresentationBuilder<Item> var body: Body { get }
}

extension TransferRepresentation where Body == Never {
    public var body: Never { fatalError("\(Self.self) has no body") }
}

extension Never: TransferRepresentation {
    public typealias Item = Never
    public typealias Body = Never

    /// Its own, which every protocol with a `body` it conforms to takes
    /// (SwiftUI's `View` and others among them).
    public var body: Never { fatalError("Never has no body") }
}

/// Makes an item from a transferred file, or says it can't (nil: not this
/// file's type).
typealias Importer = @Sendable (URL) async throws -> Any?

/// A representation of the framework's own: how it makes the item from a
/// transferred file, in the order tried.
protocol ImportingRepresentation {
    var importers: [Importer] { get }
}

/// How a representation makes its item: its own way, or its body's.
private func importers(of representation: some TransferRepresentation) -> [Importer] {
    if let own = representation as? any ImportingRepresentation { return own.importers }
    return importers(of: representation.body)
}

/// Several representations, tried in order: what a
/// `@TransferRepresentationBuilder` makes of more than one.
public struct TupleTransferRepresentation<Item: Transferable, Value: Sendable>: TransferRepresentation, ImportingRepresentation {
    let importers: [Importer]

    public var body: some TransferRepresentation { ImporterList<Item>(importers: importers) }
}

private struct ImporterList<Item: Transferable>: TransferRepresentation, ImportingRepresentation {
    typealias Body = Never
    let importers: [Importer]
}

/// Composes a type's representations, as `transferRepresentation`'s body.
@resultBuilder
public struct TransferRepresentationBuilder<Item: Transferable> {
    public static func buildExpression<Content: TransferRepresentation>(_ content: Content) -> Content where Content.Item == Item {
        content
    }

    public static func buildBlock<Content: TransferRepresentation>(_ content: Content) -> Content where Content.Item == Item {
        content
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation>(
        _ content1: C1, _ content2: C2
    ) -> TupleTransferRepresentation<Item, (C1, C2)> where C1.Item == Item, C2.Item == Item {
        TupleTransferRepresentation(importers: importers(of: content1) + importers(of: content2))
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3)> where C1.Item == Item, C2.Item == Item, C3.Item == Item {
        TupleTransferRepresentation(importers: importers(of: content1) + importers(of: content2) + importers(of: content3))
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4)].flatMap { $0 })
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation, C5: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4, _ content5: C5
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4, C5)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item, C5.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4), importers(of: content5)].flatMap { $0 })
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation, C5: TransferRepresentation, C6: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4, _ content5: C5, _ content6: C6
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4, C5, C6)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item, C5.Item == Item, C6.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4), importers(of: content5), importers(of: content6)].flatMap { $0 })
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation, C5: TransferRepresentation, C6: TransferRepresentation, C7: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4, _ content5: C5, _ content6: C6, _ content7: C7
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4, C5, C6, C7)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item, C5.Item == Item, C6.Item == Item, C7.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4), importers(of: content5), importers(of: content6), importers(of: content7)].flatMap { $0 })
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation, C5: TransferRepresentation, C6: TransferRepresentation, C7: TransferRepresentation, C8: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4, _ content5: C5, _ content6: C6, _ content7: C7, _ content8: C8
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4, C5, C6, C7, C8)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item, C5.Item == Item, C6.Item == Item, C7.Item == Item, C8.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4), importers(of: content5), importers(of: content6), importers(of: content7), importers(of: content8)].flatMap { $0 })
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation, C5: TransferRepresentation, C6: TransferRepresentation, C7: TransferRepresentation, C8: TransferRepresentation, C9: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4, _ content5: C5, _ content6: C6, _ content7: C7, _ content8: C8, _ content9: C9
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4, C5, C6, C7, C8, C9)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item, C5.Item == Item, C6.Item == Item, C7.Item == Item, C8.Item == Item, C9.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4), importers(of: content5), importers(of: content6), importers(of: content7), importers(of: content8), importers(of: content9)].flatMap { $0 })
    }

    public static func buildBlock<C1: TransferRepresentation, C2: TransferRepresentation, C3: TransferRepresentation, C4: TransferRepresentation, C5: TransferRepresentation, C6: TransferRepresentation, C7: TransferRepresentation, C8: TransferRepresentation, C9: TransferRepresentation, C10: TransferRepresentation>(
        _ content1: C1, _ content2: C2, _ content3: C3, _ content4: C4, _ content5: C5, _ content6: C6, _ content7: C7, _ content8: C8, _ content9: C9, _ content10: C10
    ) -> TupleTransferRepresentation<Item, (C1, C2, C3, C4, C5, C6, C7, C8, C9, C10)> where C1.Item == Item, C2.Item == Item, C3.Item == Item, C4.Item == Item, C5.Item == Item, C6.Item == Item, C7.Item == Item, C8.Item == Item, C9.Item == Item, C10.Item == Item {
        TupleTransferRepresentation(importers: [importers(of: content1), importers(of: content2), importers(of: content3), importers(of: content4), importers(of: content5), importers(of: content6), importers(of: content7), importers(of: content8), importers(of: content9), importers(of: content10)].flatMap { $0 })
    }
}

/// An item made from another `Transferable` type: from a `URL` (a dropped
/// file's), `Data`, a `String`, or a type of the app's own.
public struct ProxyRepresentation<Item: Transferable, ProxyRepresentation: Transferable>: TransferRepresentation, ImportingRepresentation {
    public typealias Body = Never
    let importers: [Importer]

    public init(importing: @escaping @Sendable (ProxyRepresentation) async throws -> Item) {
        importers = [{ file in
            guard let proxy = try await transferredItem(ProxyRepresentation.self, from: file) else { return nil }
            return try await importing(proxy)
        }]
    }
}

/// A file as it was transferred: where it is, and whether that is the
/// original (else a copy the receiver may move).
public struct ReceivedTransferredFile {
    public let file: URL
    public let isOriginalFile: Bool
}

/// An item made from a transferred file of a content type.
public struct FileRepresentation<Item: Transferable>: TransferRepresentation, ImportingRepresentation {
    public typealias Body = Never
    let importers: [Importer]

    public init(
        importedContentType: UTType, shouldAttemptToOpenInPlace: Bool = false,
        importing: @escaping @Sendable (ReceivedTransferredFile) async throws -> Item
    ) {
        importers = [{ file in
            guard _isOfType(file, importedContentType) else { return nil }
            return try await importing(ReceivedTransferredFile(file: file, isOriginalFile: shouldAttemptToOpenInPlace))
        }]
    }
}

/// An item made from the bytes of a transferred file of a content type.
public struct DataRepresentation<Item: Transferable>: TransferRepresentation, ImportingRepresentation {
    public typealias Body = Never
    let importers: [Importer]

    public init(importedContentType: UTType, importing: @escaping @Sendable (Data) async throws -> Item) {
        importers = [{ file in
            guard _isOfType(file, importedContentType) else { return nil }
            return try await importing(try Data(contentsOf: file))
        }]
    }
}

// MARK: - Importing

/// Whether a file is of `type`, by its extension; a file whose extension
/// says nothing is let through (the importer decides).
private func _isOfType(_ file: URL, _ type: UTType) -> Bool {
    guard let fileType = UTType(filenameExtension: file.pathExtension) else { return true }
    return fileType.conforms(to: type)
}

/// The item a transferred file makes, by its type's representations in
/// order; nil when none takes the file. What a drop and a picker hand over
/// for a type other than `URL`, `Data` and `String`.
package func transferredItem<T: Transferable>(_ type: T.Type, from file: URL) async throws -> T? {
    if T.self == URL.self { return file as? T }
    if T.self == Data.self { return try Data(contentsOf: file) as? T }
    if T.self == String.self { return String(decoding: try Data(contentsOf: file), as: UTF8.self) as? T }
    var lastError: (any Error)?
    for importer in importers(of: T.transferRepresentation) {
        do {
            if let item = try await importer(file) as? T { return item }
        } catch {
            lastError = error
        }
    }
    if let lastError { throw lastError }
    return nil
}
