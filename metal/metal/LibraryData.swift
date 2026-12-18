// Libraries from data and from a file, as Apple's Metal loads a compiled
// .metallib: `makeLibrary(data:)` and `makeLibrary(URL:)`. Off Apple's
// platforms the bytes are Metal Shading Language source (UTF-8), translated
// as `makeLibrary(source:options:)` translates it, so the same call loads a
// .metallib on Apple's platforms and the .metal source elsewhere. A compiled
// .metallib is Apple's GPU code: it is refused with an error that says to
// ship the source.

public import Foundation

extension MTLDevice {
    /// A library from a file: Metal Shading Language source off Apple's
    /// platforms (where Apple's Metal takes a .metallib), translated as
    /// `makeLibrary(source:options:)` translates it. A file that isn't MSL
    /// source (a .metallib) is an `MTLLibraryError.unsupported`, one that
    /// can't be read `.fileNotFound`.
    public func makeLibrary(URL url: URL) throws -> any MTLLibrary {
        guard url.isFileURL else {
            throw MTLLibraryError(.fileNotFound, "\(url) isn't a file's URL: a library is loaded from a file")
        }
        let contents: Data
        do {
            contents = try Data(contentsOf: url)
        } catch {
            throw MTLLibraryError(.fileNotFound, "can't read the library at \(url.path): \(error)")
        }
        return try contents.withUnsafeBytes { try _isomerMakeLibrary(bytes: $0) }
    }

    /// A library from data: Metal Shading Language source (UTF-8) off
    /// Apple's platforms (where Apple's Metal takes a .metallib's bytes, as
    /// `__DispatchData`), translated as `makeLibrary(source:options:)`
    /// translates it. Any bytes are taken: `Data`, `[UInt8]`, and
    /// `DispatchData` where Dispatch has it (not on the web). Data that
    /// isn't MSL source (a .metallib) is an `MTLLibraryError.unsupported`.
    public func makeLibrary(data: some DataProtocol) throws -> any MTLLibrary {
        try [UInt8](data).withUnsafeBytes { try _isomerMakeLibrary(bytes: $0) }
    }

    /// `makeLibrary(data:)`'s work on bytes: what metal-cpp's
    /// `Device::newLibrary(dispatch_data_t, …)` calls. Isomer's own.
    public func _isomerMakeLibrary(bytes: UnsafeRawBufferPointer) throws -> any MTLLibrary {
        try makeLibrary(source: try mslSource(bytes), options: nil)
    }
}

/// What a .metallib's file starts with.
private let metallibMagic: [UInt8] = Array("MTLB".utf8)

/// The MSL source in `bytes`: UTF-8 text (a byte-order mark and a C string's
/// terminating NULs taken off), or an error naming what it is instead.
func mslSource(_ bytes: UnsafeRawBufferPointer) throws -> String {
    let refusal = "a .metallib can't be loaded off Apple's platforms; ship the MSL source (the .metal file's text) and load that"
    if bytes.starts(with: metallibMagic) {
        throw MTLLibraryError(.unsupported, "the data is a compiled .metallib: \(refusal)")
    }
    var text = bytes[...]
    while text.last == 0 { text = text.dropLast() }
    if text.starts(with: [0xEF, 0xBB, 0xBF]) { text = text.dropFirst(3) }
    guard !text.isEmpty else {
        throw MTLLibraryError(.unsupported, "the data is empty: \(refusal)")
    }
    var source = ""
    var decoder = UTF8()
    var iterator = text.makeIterator()
    decoding: while true {
        switch decoder.decode(&iterator) {
        case .scalarValue(let scalar) where scalar != "\0":
            source.unicodeScalars.append(scalar)
        case .emptyInput:
            break decoding
        case .scalarValue, .error:
            throw MTLLibraryError(.unsupported, "the data isn't Metal Shading Language source (UTF-8 text): \(refusal)")
        }
    }
    return source
}
