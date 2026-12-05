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

extension Transferable {
    /// None of its own: `Data`, `URL` and `String` are made directly.
    public static var transferRepresentation: _NoTransferRepresentation<Self> { _NoTransferRepresentation() }
}

extension Data: Transferable {}
extension URL: Transferable {}
extension String: Transferable {}
/// No item: a share preview without an image or icon (`SharePreview<Never, Never>`).
extension Never: Transferable {}

// MARK: - Representations

/// One way a `Transferable` type is made from what is transferred.
public protocol TransferRepresentation<Item>: Sendable {
    associatedtype Item: Transferable

    /// How the item is made from a transferred file, in the order tried.
    /// (Isomer's; Apple's is private.)
    var _importers: [_TransferImporter] { get }
}

extension TransferRepresentation {
    public var _importers: [_TransferImporter] { [] }
}

/// Makes an item from a transferred file, or says it can't (nil: not this
/// file's type).
public struct _TransferImporter: Sendable {
    let make: @Sendable (URL) async throws -> Any?

    init(_ make: @escaping @Sendable (URL) async throws -> Any?) {
        self.make = make
    }
}

/// A type with no representation of its own.
public struct _NoTransferRepresentation<Item: Transferable>: TransferRepresentation {
    public init() {}
}

/// Several representations, tried in order: what a
/// `@TransferRepresentationBuilder` makes.
public struct _TransferRepresentationList<Item: Transferable>: TransferRepresentation {
    public let _importers: [_TransferImporter]

    init(_ importers: [_TransferImporter]) {
        _importers = importers
    }
}

/// Composes a type's representations, as `transferRepresentation`'s body.
@resultBuilder
public struct TransferRepresentationBuilder<Item: Transferable> {
    public static func buildExpression<R: TransferRepresentation>(_ representation: R) -> _TransferRepresentationList<Item>
    where R.Item == Item {
        _TransferRepresentationList(representation._importers)
    }

    public static func buildBlock(_ parts: _TransferRepresentationList<Item>...) -> _TransferRepresentationList<Item> {
        _TransferRepresentationList(parts.flatMap(\._importers))
    }

    public static func buildOptional(_ part: _TransferRepresentationList<Item>?) -> _TransferRepresentationList<Item> {
        part ?? _TransferRepresentationList([])
    }

    public static func buildEither(first: _TransferRepresentationList<Item>) -> _TransferRepresentationList<Item> {
        first
    }

    public static func buildEither(second: _TransferRepresentationList<Item>) -> _TransferRepresentationList<Item> {
        second
    }

    public static func buildLimitedAvailability(_ part: _TransferRepresentationList<Item>) -> _TransferRepresentationList<Item> {
        part
    }
}

/// An item made from another `Transferable` type: from a `URL` (a dropped
/// file's), `Data`, a `String`, or a type of the app's own.
public struct ProxyRepresentation<Item: Transferable, ProxyRepresentation: Transferable>: TransferRepresentation {
    public let _importers: [_TransferImporter]

    public init(importing: @escaping @Sendable (ProxyRepresentation) async throws -> Item) {
        _importers = [_TransferImporter { file in
            guard let proxy = try await _transferredItem(ProxyRepresentation.self, from: file) else { return nil }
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
public struct FileRepresentation<Item: Transferable>: TransferRepresentation {
    public let _importers: [_TransferImporter]

    public init(
        importedContentType: UTType, shouldAttemptToOpenInPlace: Bool = false,
        importing: @escaping @Sendable (ReceivedTransferredFile) async throws -> Item
    ) {
        _importers = [_TransferImporter { file in
            guard _isOfType(file, importedContentType) else { return nil }
            return try await importing(ReceivedTransferredFile(file: file, isOriginalFile: shouldAttemptToOpenInPlace))
        }]
    }
}

/// An item made from the bytes of a transferred file of a content type.
public struct DataRepresentation<Item: Transferable>: TransferRepresentation {
    public let _importers: [_TransferImporter]

    public init(importedContentType: UTType, importing: @escaping @Sendable (Data) async throws -> Item) {
        _importers = [_TransferImporter { file in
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
/// for a type other than `URL`, `Data` and `String`. (Isomer's.)
public func _transferredItem<T: Transferable>(_ type: T.Type, from file: URL) async throws -> T? {
    if T.self == URL.self { return file as? T }
    if T.self == Data.self { return try Data(contentsOf: file) as? T }
    if T.self == String.self { return String(decoding: try Data(contentsOf: file), as: UTF8.self) as? T }
    var lastError: (any Error)?
    for importer in T.transferRepresentation._importers {
        do {
            if let item = try await importer.make(file) as? T { return item }
        } catch {
            lastError = error
        }
    }
    if let lastError { throw lastError }
    return nil
}
