import Glibc

/// The container's memory, as its cgroup counts it, and the most there was.
/// What files are cached in isn't among it: that grows until the container is
/// full and is given back when it is needed, so it says nothing of how near a
/// job is to its end.
struct Memory {
    /// The most, in bytes, and what ran then. None where no cgroup says it.
    private(set) var peak: (bytes: Int, steps: [String])?

    mutating func look(_ steps: () -> [String]) {
        guard let now = Self.now, now > peak?.bytes ?? 0 else { return }
        peak = (now, steps())
    }

    /// What can't be given back: the programs' own, shared memory and the
    /// kernel's for them.
    static var now: Int? { Self.text("memory.stat").flatMap(Self.used) }

    static func used(_ stat: String) -> Int? {
        var values: [Substring: Int] = [:]
        for line in stat.split(separator: "\n") {
            let words = line.split(separator: " ")
            if words.count == 2, let value = Int(words[1]) { values[words[0]] = value }
        }
        guard let own = values["anon"] else { return nil }
        return own + (values["shmem"] ?? 0) + (values["kernel"] ?? 0) - (values["slab_reclaimable"] ?? 0)
    }

    /// The container's limit; none where it has none.
    static var limit: Int? { text("memory.max").flatMap { Int($0.prefix { $0 != "\n" }) } }

    /// 21.4 GB, in the units limits are given in (1024's).
    static func words(_ bytes: Int) -> String {
        let tenths = (bytes * 10 + (1 << 29)) >> 30
        return "\(tenths / 10).\(tenths % 10) GB"
    }

    private static func text(_ name: String) -> String? {
        guard let file = fopen("/sys/fs/cgroup/\(name)", "r") else { return nil }
        defer { fclose(file) }
        var bytes = [UInt8](repeating: 0, count: 16384)
        let count = fread(&bytes, 1, bytes.count, file)
        return count > 0 ? String(decoding: bytes[..<count], as: UTF8.self) : nil
    }
}
