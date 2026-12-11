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

/// What it has seen: "frames=N presented=P unpresented=U temporary=T
/// released=R events=E last=<kind phase x,y>". presented and unpresented
/// count the drawables whose presentedTime was (or wasn't) set a frame on;
/// temporary, a self-destroying link's frames; released, input handlers the
/// host let go.
const char *isomer_metal_cpp_surface_state(void);

/// Stops the display link (its frames stop), and starts it again.
void isomer_metal_cpp_surface_stop(void);
void isomer_metal_cpp_surface_resume(void);

/// How frames present from now on: 0 presentDrawable before commit, 1 the
/// drawable's present() after commit, 2 presentDrawable after commit
/// (refused). Resets presented and unpresented.
void isomer_metal_cpp_surface_mode(int32_t mode);

/// A new input handler (the old one released) that removes itself from
/// inside its call on a pointer's end.
void isomer_metal_cpp_surface_remove_handler_on_end(void);

/// Pauses the link and starts a second that destroys itself from inside its
/// third frame (temporary counts them).
void isomer_metal_cpp_surface_self_destroying_link(void);

#ifdef __cplusplus
}
#endif
