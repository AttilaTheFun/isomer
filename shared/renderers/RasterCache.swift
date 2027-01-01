// What a GPU renderer has uploaded (a run of text, a picture), kept for the
// next frame that shows it: up to a number of entries, and up to a size. No
// GPU in here: MetalRenderer.swift's textures, a test's strings.

/// Beyond either limit the least recently drawn go, never one this frame
/// drew: a frame that needs more than the limits keeps all of it (the cache
/// over them until a later frame needs less), where evicting in the order
/// they were made had such a frame make every one again, every frame.
struct RasterCache<Key: Hashable, Value> {
    private struct Entry {
        var value: Value
        let bytes: Int
        var lastUsed: Int
    }

    let most: Int
    let mostBytes: Int
    private var entries: [Key: Entry] = [:]
    /// How much the entries hold.
    private(set) var bytes = 0
    private var frame = 0

    init(most: Int, mostBytes: Int) {
        self.most = most
        self.mostBytes = mostBytes
    }

    var count: Int { entries.count }

    mutating func beginFrame() { frame &+= 1 }

    /// The value, marked as drawn this frame.
    mutating func use(_ key: Key) -> Value? {
        guard let index = entries.index(forKey: key) else { return nil }
        entries.values[index].lastUsed = frame
        return entries.values[index].value
    }

    /// Keeps a value, and answers those that had to go for it: down to three
    /// quarters of the limit it is over, so that a run of misses doesn't sort
    /// the cache for each.
    mutating func keep(_ value: Value, bytes size: Int, for key: Key) -> [Value] {
        var gone: [Value] = []
        if let old = entries.updateValue(Entry(value: value, bytes: size, lastUsed: frame), forKey: key) {
            bytes -= old.bytes
            gone.append(old.value)
        }
        bytes += size
        let tooMany = entries.count > most, tooLarge = bytes > mostBytes
        guard tooMany || tooLarge else { return gone }
        for (key, entry) in entries.filter({ $0.value.lastUsed != frame }).sorted(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            guard (tooMany && entries.count > most * 3 / 4) || (tooLarge && bytes > mostBytes / 4 * 3) else { break }
            remove(key)
            gone.append(entry.value)
        }
        return gone
    }

    /// Drops what `isGone` says, and answers it.
    mutating func removeAll(where isGone: (Key) -> Bool) -> [Value] {
        let keys = entries.keys.filter(isGone)
        return keys.compactMap { remove($0) }
    }

    /// Forgets everything, as it was lost with its device.
    mutating func removeAll() {
        entries = [:]
        bytes = 0
    }

    @discardableResult
    private mutating func remove(_ key: Key) -> Value? {
        guard let entry = entries.removeValue(forKey: key) else { return nil }
        bytes -= entry.bytes
        return entry.value
    }
}
