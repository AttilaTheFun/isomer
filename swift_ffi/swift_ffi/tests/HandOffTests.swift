import IsomerFFI
import Testing

/// An instance handed to an async call's task is in flight until the task
/// lets it go (debug builds), so a call on it meanwhile is caught by the
/// invoke entry's check; values aren't tracked (nothing shared to race).
@Suite struct HandOffTests {
    final class Instance {}

    @Test func anInstanceIsInFlightWhileAnAsyncCallHoldsIt() {
        #if DEBUG
        let instance = Instance()
        #expect(!swiftFFIIsInFlight(instance))
        var first: SwiftFFIHandOff<Instance>? = SwiftFFIHandOff(instance)
        var second: SwiftFFIHandOff<Instance>? = SwiftFFIHandOff(instance)
        #expect(swiftFFIIsInFlight(instance))
        first = nil
        #expect(swiftFFIIsInFlight(instance), "a second call still holds it")
        second = nil
        #expect(!swiftFFIIsInFlight(instance), "let go by both")
        _ = (first, second)
        #else
        #expect(!swiftFFIIsInFlight(Instance()), "release builds track nothing")
        #endif
    }

    @Test func aValueIsNotTracked() {
        let box = SwiftFFIHandOff(42)
        #expect(!swiftFFIIsInFlight(box.value))
    }
}
