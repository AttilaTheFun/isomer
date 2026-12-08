// The C++ check's entry (Triangle.cpp), for the Swift program that runs it.

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Draws the Metal render check's picture through the metal-cpp-compatible
/// headers into a 64 x 64 RGBA8 texture and copies its pixels to `pixels`
/// (64 * 64 * 4 bytes). NULL where every step worked, else what failed.
const char *isomer_metal_cpp_render_check(uint8_t *pixels);

/// Checks NS::Object's counting through the headers: retain, release,
/// autorelease pools, NS::SharedPtr. NULL where it holds, else what didn't.
const char *isomer_metal_cpp_ownership_check(void);

#ifdef __cplusplus
}
#endif
