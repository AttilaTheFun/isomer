// Array<Element> as a bridgeable value, following the generic-container
// pattern established in Result+Bridgeable.swift: the elements encode into
// `.list` in order. Usable wherever erased values flow — generic arguments,
// closure arguments, `Result` payloads, `Lazy` payloads — whenever `Element`
// is itself bridgeable.

extension Array: Bridgeable where Element: Bridgeable {
    public init(bridgeValue: BridgeValue) throws {
        // `[UInt8]` keeps its dedicated `.bytes` wire form (a byte buffer,
        // not an element list). Taken by comparing the types, not by a cast:
        // `raw as? [Element]` in generic code is a runtime array cast that
        // checks every element, tens of thousands for a 30 KB body, on
        // whichever thread decodes it (Android's main thread).
        if case .bytes(let raw) = bridgeValue, Element.self == UInt8.self {
            self = unsafeBitCast(raw, to: [Element].self)
            return
        }
        guard case .list(let items) = bridgeValue else {
            throw BridgeDecodingError("expected Array, got \(bridgeValue)")
        }
        self = try items.map { try Element(bridgeValue: $0) }
    }

    public var bridgeValue: BridgeValue {
        // The same in reverse: one buffer, not a cast element by element.
        if Element.self == UInt8.self { return .bytes(unsafeBitCast(self, to: [UInt8].self)) }
        return .list(map(\.bridgeValue))
    }
}
