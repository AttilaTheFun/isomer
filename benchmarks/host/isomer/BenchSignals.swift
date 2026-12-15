// What Isomer's benchmark apps tell the native bench host (host/android,
// host/ios): the same three calls the other frameworks make through their
// own bridges. On Android the host is Kotlin, reached through this swift_ffi
// interface (BenchSignalsInstaller.kt installs it); on iOS it is BenchHost
// itself, in the same process (BenchSignalsApple.swift).

import IsomerFFI

@ExportedInterface(namespace: "bench")
public protocol BenchSignals {
    func contentReady()
    func begin(kind: String)
    func changed(kind: String)
}

/// Installs the host's signals (Android's Kotlin calls it as the app starts).
@ExportedFunction(namespace: "bench")
public func installBenchSignals(signals: any BenchSignals) {
    Bench.signals = signals
}

/// The app's side: each call does nothing until a host installed signals.
public enum Bench {
    nonisolated(unsafe) public static var signals: (any BenchSignals)?

    public static func contentReady() { signals?.contentReady() }
    public static func begin(_ kind: String) { signals?.begin(kind: kind) }
    public static func changed(_ kind: String) { signals?.changed(kind: kind) }
}
