// Starting a program that can be stopped: the apps, hubs and launchers Isomer's
// tools start.

// (Not where Foundation has no Process.)
#if !os(WASI) && !os(Android) && !(os(iOS) || os(tvOS) || os(watchOS) || os(visionOS))

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension Process {
    /// `run()`, with no signal blocked in the program. On Linux it inherits
    /// those its starter's thread blocks, and the threads Swift's async code
    /// runs on (Dispatch's) block nearly all: a program started there never
    /// heard SIGTERM, and stayed after `terminate()`.
    @_spi(IsomerLaunching)
    public func runHearingSignals() throws {
        #if canImport(Glibc) || canImport(Musl)
        var none = sigset_t()
        var before = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &before)
        defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
        #endif
        try run()
    }
}

#endif
