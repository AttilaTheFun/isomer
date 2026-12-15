// Isomer's benchmark apps on iOS: BenchSignals over BenchHost, in-process.

import BenchHost

public final class AppleBenchSignals: BenchSignals {
    public init() {}

    public func contentReady() { MainActor.assumeIsolated { BenchHost.shared.contentReady() } }
    public func begin(kind: String) { MainActor.assumeIsolated { BenchHost.shared.begin(kind) } }
    public func changed(kind: String) { MainActor.assumeIsolated { BenchHost.shared.changed(kind) } }
}

/// The iPhone app's signals are BenchHost's, installed as the app starts.
@MainActor
func installPlatformBenchSignals() {
    BenchHost.shared.install()
    Bench.signals = AppleBenchSignals()
}
