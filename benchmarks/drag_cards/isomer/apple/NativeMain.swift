// The drag repro on Apple's own SwiftUI: DragCards.swift as it is, its
// entry point renamed `drag_cards_main` (BUILD.bazel), started here after
// the bench host, which records each drag (benchmarks/README.md, "Drag").

import BenchHost
import Foundation

@_silgen_name("drag_cards_main")
func dragCardsMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@main
enum DragCardsNativeMain {
    @MainActor static func main() {
        BenchHost.shared.installForDrags()
        exit(dragCardsMain(CommandLine.argc, CommandLine.unsafeArgv))
    }
}
