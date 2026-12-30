// A zip's plain files, read from its central directory: what GitHub hands an
// artifact over as. It extracts nothing to disk and follows no path; every
// entry's name, kind and size is there to be judged before its bytes are.

import CZlib
import Foundation

struct Archive {
    struct Entry {
        /// As written, any byte in it.
        let name: [UInt8]
        /// The Unix mode, 0 where the archive gives none.
        let mode: UInt32
        let size: Int
        fileprivate let method: Int
        fileprivate let checksum: UInt32
        fileprivate let packedSize: Int
        fileprivate let offset: Int

        /// A regular file, or one the archive doesn't say the kind of.
        var isPlain: Bool { mode & 0o170000 == 0 || mode & 0o170000 == 0o100000 }
    }

    private let bytes: [UInt8]
    let entries: [Entry]

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        // The end record: 22 bytes, then a comment that makes the file's end.
        guard bytes.count >= 22 else { throw Refusal("not a zip") }
        var end = bytes.count - 22
        while end >= 0, end >= bytes.count - 22 - 0xFFFF {
            if number(bytes, end, 4) == 0x0605_4B50, end + 22 + number(bytes, end + 20, 2) == bytes.count { break }
            end -= 1
        }
        guard end >= 0, end >= bytes.count - 22 - 0xFFFF else { throw Refusal("not a zip") }
        let count = number(bytes, end + 10, 2)
        var at = number(bytes, end + 16, 4)
        // Zip64's marks: far above what a set of pictures is.
        guard number(bytes, end + 4, 4) == 0, count != 0xFFFF, at != 0xFFFF_FFFF else { throw Refusal("a zip of another kind") }
        var entries: [Entry] = []
        for _ in 0..<count {
            guard at + 46 <= end, number(bytes, at, 4) == 0x0201_4B50 else { throw Refusal("a broken zip") }
            let name = number(bytes, at + 28, 2)
            let next = at + 46 + name + number(bytes, at + 30, 2) + number(bytes, at + 32, 2)
            guard next <= end else { throw Refusal("a broken zip") }
            guard number(bytes, at + 8, 2) & 1 == 0 else { throw Refusal("an encrypted zip") }
            entries.append(Entry(
                name: Array(bytes[(at + 46)..<(at + 46 + name)]), mode: UInt32(number(bytes, at + 38, 4) >> 16),
                size: number(bytes, at + 24, 4), method: number(bytes, at + 10, 2),
                checksum: UInt32(number(bytes, at + 16, 4)), packedSize: number(bytes, at + 20, 4), offset: number(bytes, at + 42, 4)))
            at = next
        }
        guard at == end else { throw Refusal("a broken zip") }
        self.entries = entries
    }

    /// The file's bytes: as many as its entry says, and with its checksum.
    func contents(of entry: Entry) throws -> [UInt8] {
        let name = String(decoding: entry.name, as: UTF8.self)
        guard entry.offset + 30 <= bytes.count, number(bytes, entry.offset, 4) == 0x0403_4B50 else { throw Refusal("a broken zip: \(name)") }
        // Its own header's name and extra field, whose lengths may be others.
        let start = entry.offset + 30 + number(bytes, entry.offset + 26, 2) + number(bytes, entry.offset + 28, 2)
        guard start + entry.packedSize <= bytes.count else { throw Refusal("a broken zip: \(name)") }
        let packed = bytes[start..<(start + entry.packedSize)]
        let contents: [UInt8]
        switch entry.method {
        case 0: contents = Array(packed)
        case 8: contents = try inflated(packed, size: entry.size, name: name)
        default: throw Refusal("packed in a way not known: \(name)")
        }
        let checksum = contents.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
        guard contents.count == entry.size, UInt32(checksum) == entry.checksum else { throw Refusal("a broken file: \(name)") }
        return contents
    }

    private func inflated(_ packed: ArraySlice<UInt8>, size: Int, name: String) throws -> [UInt8] {
        // One byte more than it says it is: a longer one is seen, not cut.
        var out = [UInt8](repeating: 0, count: size + 1)
        var stream = z_stream()
        guard iso_inflate_raw_init(&stream) == Z_OK else { throw Refusal("zlib didn't start") }
        defer { inflateEnd(&stream) }
        var source = Array(packed)
        let result = source.withUnsafeMutableBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                stream.next_in = input.baseAddress
                stream.avail_in = uInt(input.count)
                stream.next_out = output.baseAddress
                stream.avail_out = uInt(output.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, Int(stream.total_out) == size else { throw Refusal("a broken file: \(name)") }
        out.removeLast()
        return out
    }
}

/// `count` bytes from `at`, the lowest first.
private func number(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int {
    (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
}
