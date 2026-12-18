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

public enum Outline {
    case circle(radius: Double)
    case square(side: Double)

    public var perimeter: Double {
        switch self {
        case .circle(let radius): 2 * 3 * radius
        case .square(let side): 4 * side
        }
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

// Left out of the header (C++ can't call them; the header says nothing of
// the first three): a closure parameter, an async function, a throwing
// one, and a main-actor-isolated one ("actor-isolated global function
// 'onMain()' can not be exposed to C++").
public func apply(_ value: Int, _ transform: (Int) -> Int) -> Int {
    transform(value)
}

public func later() async -> Int {
    1
}

public struct Odd: Error {}

public func checkedHalf(_ value: Int) throws -> Int {
    guard value.isMultiple(of: 2) else { throw Odd() }
    return value / 2
}

@MainActor public func onMain() -> Int {
    1
}
