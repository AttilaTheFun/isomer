// Runs the Metal checks (metal/tests/checks) on the OpenGL ES backend in a
// headless context; exits non-zero if one fails.

import IsomerMetal
import IsomerMetalGLES
import Metal
import MetalChecks

#if canImport(Glibc)
import Glibc
#endif

if let problem = makeHeadlessContext() {
    print("FAIL \(problem)")
    exit(1)
}
currentMetalBackend = GLESMetalBackend()
var failed = false
runMetalChecks(report: { line in
    print(line)
    if line.hasPrefix("FAIL") { failed = true }
})
exit(failed ? 1 : 0)
