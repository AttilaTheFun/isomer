// The drag repro on Isomer's frameworks, drawn by Apple's tree head:
// DragCards.swift compiled against Isomer (apple/compiled), its tree drawn
// with Apple's SwiftUI by IsomerTreeView through WasmView, over the native
// engine. The bench host records each drag, with the tree head's own
// counters (the node views it evaluated, its ops by how they applied).

import BenchHost
import IsomerNativeRuntime
import IsomerTree
import IsomerWasmView
import SwiftUI

@main
struct DragCardsTreeHeadApp: App {
    init() {
        NativeFeatureRuntime.register()
        BenchHost.shared.counters = {
            [
                "nodeBodies": Double(IsomerTreeStats.nodeBodies),
                "patches": Double(IsomerTreeStats.patches),
                "layerOps": Double(IsomerTreeStats.ops.layer),
                "attributeOps": Double(IsomerTreeStats.ops.attributes),
                "structureOps": Double(IsomerTreeStats.ops.structure),
            ]
        }
        BenchHost.shared.installForDrags()
    }

    var body: some Scene {
        WindowGroup {
            WasmView(provider: CompiledFeatureProvider())
                .ignoresSafeArea()
        }
    }
}
