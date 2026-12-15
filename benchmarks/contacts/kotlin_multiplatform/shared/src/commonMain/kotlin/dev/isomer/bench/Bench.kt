// The native bench host's three calls (benchmarks/README.md), as the shared
// app makes them: the Android activity answers them with BenchHost.kt, the
// iPhone app with BenchHost.swift.

package dev.isomer.bench

interface Bench {
    /** The app's first content is up. */
    fun contentReady()

    /** A span that starts in the app's own code (a search's) starts. */
    fun begin(kind: String)

    /** The change `kind` asked for is ready; the host times it to the next frame. */
    fun changed(kind: String)
}
