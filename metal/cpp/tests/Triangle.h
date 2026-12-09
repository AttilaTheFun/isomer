// The C++ check's entry (Triangle.cpp), for the Swift program that runs it.

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// What the render check calls once: NULL where every step worked and
/// `pixels` holds the frame, else what failed.
typedef void (*IsomerMetalCppRenderDone)(void *context, const char *failure);

/// Draws the Metal render check's picture through the metal-cpp-compatible
/// headers into a 64 x 64 RGBA8 texture and copies its pixels to `pixels`
/// (64 * 64 * 4 bytes, kept until `done`) once the frame completes: before
/// it returns on a backend that completes as it commits (OpenGL ES), later
/// on one that completes on its own (WebGPU).
void isomer_metal_cpp_render_check(uint8_t *pixels, IsomerMetalCppRenderDone done, void *context);

/// Checks NS::Object's counting through the headers: retain, release,
/// autorelease pools, NS::SharedPtr. NULL where it holds, else what didn't.
const char *isomer_metal_cpp_ownership_check(void);

/// Checks function constants' failures through the headers: a function made
/// without its constant's value makes no pipeline, and a value of the wrong
/// or an unsupported type is an error, each naming the constant. NULL where
/// they hold, else what didn't.
const char *isomer_metal_cpp_function_constant_check(void);

#ifdef __cplusplus
}
#endif
