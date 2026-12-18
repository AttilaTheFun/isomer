// Swift exposed to C++ (reverse interop): built with
// -cxx-interoperability-mode=default, its public declarations are in the
// generated header (Geometry-Swift.h) under `namespace Geometry`.

public func area(width: Int, height: Int) -> Int {
    width * height
}

public struct Size {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public var area: Double { width * height }

    public func scaled(by factor: Double) -> Size {
        Size(width: width * factor, height: height * factor)
    }
}

public final class Counter {
    public private(set) var value = 0

    public init() {}

    public func increment(by amount: Int) {
        value += amount
    }
}

public enum Corner {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    public var isLeading: Bool {
        self == .topLeading || self == .bottomLeading
    }
}

public func greeting(name: String) -> String {
    "Hello, \(name)"
}

public func sum(_ values: [Int]) -> Int {
    values.reduce(0, +)
}

public func maybeHalf(_ value: Int) -> Int? {
    value.isMultiple(of: 2) ? value / 2 : nil
}

// Not in the header (C++ can't call them): a closure parameter and an
// async function.
public func apply(_ value: Int, _ transform: (Int) -> Int) -> Int {
    transform(value)
}

public func later() async -> Int {
    1
}
