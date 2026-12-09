// The C++ surface check's entry (SurfaceTriangle.cpp), for the Swift program
// that runs it (//metal/tests/surface_web).

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Starts drawing a triangle on surface `surface` every display frame,
/// through CA::MetalLayer and Isomer::DisplayLink, and counting the
/// surface's input through Isomer::setSurfaceEventHandler. NULL where it
/// started, else what failed.
const char *isomer_metal_cpp_surface_start(int32_t surface);

/// The frames drawn so far, and the input events seen: "frames=N
/// events=E last=<kind phase x,y>".
const char *isomer_metal_cpp_surface_state(void);

/// Stops the display link (its frames stop).
void isomer_metal_cpp_surface_stop(void);

#ifdef __cplusplus
}
#endif
