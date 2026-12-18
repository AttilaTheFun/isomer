// The C++ side's entry point, called from Swift (forward interop):
// main.swift calls checks::run(), which calls back into Swift (Geometry).
#pragma once

namespace checks {

// The number of failed checks (each printed as a "FAIL" line).
int run();

}  // namespace checks
