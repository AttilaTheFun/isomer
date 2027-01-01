// What a GPU renderer keeps for its next frames (shared/renderers/RasterCache.swift).

@MainActor
func checkRasterCache() {
    // By count: the least recently drawn go, down to three quarters.
    var cache = RasterCache<Int, String>(most: 8, mostBytes: 1000)
    for key in 0..<8 {
        cache.beginFrame()
        expect(cache.keep("\(key)", bytes: 10, for: key) == [], "room for \(key)")
    }
    cache.beginFrame()
    expect(cache.use(0) == "0" && cache.use(9) == nil, "what is kept")
    expect(cache.keep("8", bytes: 10, for: 8) == ["1", "2", "3"], "over the count: the longest undrawn go")
    expect(cache.count == 6 && cache.bytes == 60 && cache.use(0) == "0", "three quarters are left")

    // By size, with few of them.
    cache = RasterCache(most: 8, mostBytes: 1000)
    for key in 0..<3 {
        cache.beginFrame()
        _ = cache.keep("\(key)", bytes: 300, for: key)
    }
    cache.beginFrame()
    expect(cache.keep("3", bytes: 300, for: 3) == ["0", "1"], "over the size: down to three quarters of it")
    expect(cache.count == 2 && cache.bytes == 600, "the size left")

    // A frame that needs more than the limit keeps all of it, and the next
    // one that needs less lets go.
    cache.beginFrame()
    for key in 10..<15 { _ = cache.keep("\(key)", bytes: 400, for: key) }
    expect(cache.bytes == 2000 && (10..<15).allSatisfy { cache.use($0) != nil }, "a frame's own all stay (\(cache.bytes))")
    cache.beginFrame()
    _ = cache.use(14)
    expect(cache.keep("15", bytes: 10, for: 15).count == 4 && cache.bytes == 410, "gone with the next frame (\(cache.bytes))")

    // One in another's place, and those of one source.
    expect(cache.keep("new", bytes: 20, for: 15) == ["15"] && cache.bytes == 420, "the one replaced is answered")
    expect(cache.removeAll { $0 == 14 } == ["14"] && cache.bytes == 20 && cache.count == 1, "those asked for go")
    cache.removeAll()
    expect(cache.count == 0 && cache.bytes == 0, "all of them")
}
