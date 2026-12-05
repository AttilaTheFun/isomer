// Runs the Metal checks (metal/tests/web/MetalCheck.swift's, the canvas's
// aside) on the OpenGL ES backend in a headless context.

import IsomerMetal
import IsomerMetalGLES
import Metal

struct Printer: MetalCheckReporter {
    func report(line: String) { print(line) }
}

if let problem = makeHeadlessContext() {
    print("FAIL \(problem)")
} else {
    currentMetalBackend = GLESMetalBackend()
    metalCheckRun(reporter: Printer())
}
