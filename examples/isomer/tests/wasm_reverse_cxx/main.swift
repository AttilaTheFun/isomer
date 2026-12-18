// Swift calls C++ (checks::run, forward interop), whose checks call back
// into Swift through Geometry's generated header (reverse interop).
import Checks

let failures = checks.run()
print(failures == 0 ? "ok" : "FAIL \(failures) C++ checks")
