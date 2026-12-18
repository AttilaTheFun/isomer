// The C ABI of Isomer's Metal (metal/cpp/IsomerMetalC.swift implements it):
// what metal/cpp/include's metal-cpp-compatible headers call. Every object
// is an opaque pointer to a Swift object of Isomer's Metal (a device, a
// buffer, a descriptor, ...), reference-counted as metal-cpp's objects are:
// `new…`/`create`/`alloc` answer it retained (+1), getters answer it
// unretained (+0, owned by its receiver), and the objects metal-cpp's API
// hands out autoreleased (a command buffer, an encoder, a string made on the
// fly, an error) go into the innermost autorelease pool (+0 until it drains).
//
// A descriptor's properties are read and written by kind of value and an id
// (IsoMTLProperty): one call per kind rather than one per property.

#ifndef ISOMER_METAL_C_H
#define ISOMER_METAL_C_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void *IsoObject;

// MARK: Objects

IsoObject isomer_ns_retain(IsoObject object);
void isomer_ns_release(IsoObject object);
IsoObject isomer_ns_autorelease(IsoObject object);
uint64_t isomer_ns_retain_count(IsoObject object);

/// An autorelease pool made innermost (+1: drained by its release).
IsoObject isomer_ns_autorelease_pool_push(void);
/// Drains `pool` and every pool made after it, releasing what they hold.
void isomer_ns_autorelease_pool_pop(IsoObject pool);

// MARK: Strings and errors

/// A string of `utf8`'s bytes (+1); NULL for a NULL `utf8`.
IsoObject isomer_ns_string_create(const char *utf8);
/// Its UTF-8 bytes, NUL-terminated, valid while the string lives.
const char *isomer_ns_string_utf8(IsoObject string);
/// Its length in UTF-16 code units, as NSString counts.
uint64_t isomer_ns_string_length(IsoObject string);

/// A file's URL for `path` (an NS::String) (+1).
IsoObject isomer_ns_url_create_file(IsoObject path);
/// The URL `string` (an NS::String) says (+1), or NULL where it says none.
IsoObject isomer_ns_url_create(IsoObject string);
/// A file URL's path, NUL-terminated, valid while the URL lives.
const char *isomer_ns_url_file_system_representation(IsoObject url);

int64_t isomer_ns_error_code(IsoObject error);
/// Owned by the error (+0).
IsoObject isomer_ns_error_domain(IsoObject error);
IsoObject isomer_ns_error_localized_description(IsoObject error);

// MARK: The device

/// The device (+1), NULL where there is none (no backend connected).
IsoObject isomer_mtl_create_system_default_device(void);
IsoObject isomer_mtl_device_new_command_queue(IsoObject device);
IsoObject isomer_mtl_device_new_buffer(IsoObject device, uint64_t length, uint64_t options);
IsoObject isomer_mtl_device_new_buffer_with_bytes(IsoObject device, const void *bytes, uint64_t length, uint64_t options);
IsoObject isomer_mtl_device_new_texture(IsoObject device, IsoObject descriptor);
IsoObject isomer_mtl_device_new_sampler_state(IsoObject device, IsoObject descriptor);
IsoObject isomer_mtl_device_new_depth_stencil_state(IsoObject device, IsoObject descriptor);
/// A library from Metal Shading Language source (+1), or NULL with `*error`
/// set (autoreleased) where `error` isn't NULL.
IsoObject isomer_mtl_device_new_library_with_source(IsoObject device, IsoObject source, IsoObject options, IsoObject *error);
/// A library from `length` bytes at `bytes`: Metal Shading Language source
/// (UTF-8), where Apple's Metal takes a .metallib's (+1); NULL with `*error`
/// set (autoreleased) where it isn't MSL source or doesn't compile.
IsoObject isomer_mtl_device_new_library_with_data(IsoObject device, const void *bytes, uint64_t length, IsoObject *error);
/// A library from a file's contents (`url`, an NS::URL), as from data.
IsoObject isomer_mtl_device_new_library_with_url(IsoObject device, IsoObject url, IsoObject *error);
IsoObject isomer_mtl_device_new_render_pipeline_state(IsoObject device, IsoObject descriptor, IsoObject *error);
bool isomer_mtl_device_supports_family(IsoObject device, int64_t family);
bool isomer_mtl_device_supports_texture_sample_count(IsoObject device, uint64_t count);

// MARK: Libraries

IsoObject isomer_mtl_library_new_function(IsoObject library, IsoObject name);
/// The function specialized for its function constants' values (+1), or
/// NULL with `*error` set (autoreleased) where `error` isn't NULL.
IsoObject isomer_mtl_library_new_function_with_constants(IsoObject library, IsoObject name, IsoObject values, IsoObject *error);

/// Function constants' values (`ISO_MTL_FUNCTION_CONSTANT_VALUES`): `type`
/// is an `MTL::DataType`.
void isomer_mtl_function_constant_values_set_index(IsoObject values, const void *value, uint64_t type, uint64_t index);
void isomer_mtl_function_constant_values_set_name(IsoObject values, const void *value, uint64_t type, IsoObject name);
void isomer_mtl_function_constant_values_set_range(IsoObject values, const void *value, uint64_t type, uint64_t location, uint64_t length);
void isomer_mtl_function_constant_values_reset(IsoObject values);

// MARK: Command queues and buffers

/// Autoreleased (+0).
IsoObject isomer_mtl_command_queue_command_buffer(IsoObject queue);
IsoObject isomer_mtl_command_queue_command_buffer_with_descriptor(IsoObject queue, IsoObject descriptor);
IsoObject isomer_mtl_command_queue_command_buffer_with_unretained_references(IsoObject queue);
IsoObject isomer_mtl_command_buffer_render_command_encoder(IsoObject buffer, IsoObject descriptor);
IsoObject isomer_mtl_command_buffer_blit_command_encoder(IsoObject buffer);
void isomer_mtl_command_buffer_commit(IsoObject buffer);
/// Returns once the committed buffer has completed (scheduled): at once on
/// a backend that completes as it commits (OpenGL ES). On one that
/// completes later (WebGPU), which can't block, a buffer not yet complete
/// stops the program, saying to use a completed handler instead.
void isomer_mtl_command_buffer_wait_until_completed(IsoObject buffer);
void isomer_mtl_command_buffer_wait_until_scheduled(IsoObject buffer);
/// `handler(context, buffer)` once the buffer completes, called once.
void isomer_mtl_command_buffer_add_completed_handler(IsoObject buffer, void (*handler)(void *context, IsoObject buffer), void *context);
void isomer_mtl_command_buffer_add_scheduled_handler(IsoObject buffer, void (*handler)(void *context, IsoObject buffer), void *context);

void isomer_mtl_command_encoder_end_encoding(IsoObject encoder);
void isomer_mtl_command_encoder_push_debug_group(IsoObject encoder, IsoObject string);
void isomer_mtl_command_encoder_pop_debug_group(IsoObject encoder);
void isomer_mtl_command_encoder_insert_debug_signpost(IsoObject encoder, IsoObject string);

// MARK: Render commands

void isomer_mtl_render_set_render_pipeline_state(IsoObject encoder, IsoObject state);
/// `stage`: 0 the vertex stage, 1 the fragment stage.
void isomer_mtl_render_set_buffer(IsoObject encoder, int stage, IsoObject buffer, uint64_t offset, uint64_t index);
void isomer_mtl_render_set_buffer_offset(IsoObject encoder, int stage, uint64_t offset, uint64_t index);
void isomer_mtl_render_set_bytes(IsoObject encoder, int stage, const void *bytes, uint64_t length, uint64_t index);
void isomer_mtl_render_set_texture(IsoObject encoder, int stage, IsoObject texture, uint64_t index);
void isomer_mtl_render_set_sampler_state(IsoObject encoder, int stage, IsoObject sampler, uint64_t index);
void isomer_mtl_render_set_viewport(IsoObject encoder, double originX, double originY, double width, double height, double znear, double zfar);
void isomer_mtl_render_set_scissor_rect(IsoObject encoder, uint64_t x, uint64_t y, uint64_t width, uint64_t height);
void isomer_mtl_render_set_front_facing_winding(IsoObject encoder, uint64_t winding);
void isomer_mtl_render_set_cull_mode(IsoObject encoder, uint64_t mode);
void isomer_mtl_render_set_depth_clip_mode(IsoObject encoder, uint64_t mode);
void isomer_mtl_render_set_depth_bias(IsoObject encoder, float bias, float slopeScale, float clamp);
void isomer_mtl_render_set_triangle_fill_mode(IsoObject encoder, uint64_t mode);
void isomer_mtl_render_set_blend_color(IsoObject encoder, float red, float green, float blue, float alpha);
void isomer_mtl_render_set_depth_stencil_state(IsoObject encoder, IsoObject state);
void isomer_mtl_render_set_stencil_reference_values(IsoObject encoder, uint32_t front, uint32_t back);
void isomer_mtl_render_draw_primitives(IsoObject encoder, uint64_t type, uint64_t vertexStart, uint64_t vertexCount, uint64_t instanceCount, uint64_t baseInstance);
void isomer_mtl_render_draw_indexed_primitives(IsoObject encoder, uint64_t type, uint64_t indexCount, uint64_t indexType, IsoObject indexBuffer, uint64_t indexBufferOffset, uint64_t instanceCount, int64_t baseVertex, uint64_t baseInstance);

// MARK: Blit commands

void isomer_mtl_blit_copy_buffer_to_buffer(IsoObject encoder, IsoObject source, uint64_t sourceOffset, IsoObject destination, uint64_t destinationOffset, uint64_t size);
void isomer_mtl_blit_copy_buffer_to_texture(IsoObject encoder, IsoObject source, uint64_t sourceOffset, uint64_t sourceBytesPerRow, uint64_t sourceBytesPerImage, const uint64_t sourceSize[3], IsoObject destination, uint64_t destinationSlice, uint64_t destinationLevel, const uint64_t destinationOrigin[3]);
void isomer_mtl_blit_copy_texture_to_buffer(IsoObject encoder, IsoObject source, uint64_t sourceSlice, uint64_t sourceLevel, const uint64_t sourceOrigin[3], const uint64_t sourceSize[3], IsoObject destination, uint64_t destinationOffset, uint64_t destinationBytesPerRow, uint64_t destinationBytesPerImage);
void isomer_mtl_blit_copy_texture_to_texture(IsoObject encoder, IsoObject source, uint64_t sourceSlice, uint64_t sourceLevel, const uint64_t sourceOrigin[3], const uint64_t sourceSize[3], IsoObject destination, uint64_t destinationSlice, uint64_t destinationLevel, const uint64_t destinationOrigin[3]);
void isomer_mtl_blit_copy_texture(IsoObject encoder, IsoObject source, IsoObject destination);
void isomer_mtl_blit_fill_buffer(IsoObject encoder, IsoObject buffer, uint64_t location, uint64_t length, uint8_t value);
void isomer_mtl_blit_generate_mipmaps(IsoObject encoder, IsoObject texture);
void isomer_mtl_blit_synchronize_resource(IsoObject encoder, IsoObject resource);

// MARK: Buffers and textures

void *isomer_mtl_buffer_contents(IsoObject buffer);
void isomer_mtl_buffer_did_modify_range(IsoObject buffer, uint64_t location, uint64_t length);
/// `region`: x, y, z, width, height, depth.
void isomer_mtl_texture_replace_region(IsoObject texture, const uint64_t region[6], uint64_t level, uint64_t slice, const void *bytes, uint64_t bytesPerRow, uint64_t bytesPerImage);
void isomer_mtl_texture_get_bytes(IsoObject texture, void *bytes, uint64_t bytesPerRow, uint64_t bytesPerImage, const uint64_t region[6], uint64_t level, uint64_t slice);
IsoObject isomer_mtl_texture_new_texture_view(IsoObject texture, uint64_t pixelFormat);

// MARK: Descriptors

typedef enum IsoMTLKind {
    ISO_MTL_TEXTURE_DESCRIPTOR = 1,
    ISO_MTL_SAMPLER_DESCRIPTOR = 2,
    ISO_MTL_STENCIL_DESCRIPTOR = 3,
    ISO_MTL_DEPTH_STENCIL_DESCRIPTOR = 4,
    ISO_MTL_COMPILE_OPTIONS = 5,
    ISO_MTL_VERTEX_DESCRIPTOR = 6,
    ISO_MTL_VERTEX_ATTRIBUTE_DESCRIPTOR = 7,
    ISO_MTL_VERTEX_BUFFER_LAYOUT_DESCRIPTOR = 8,
    ISO_MTL_RENDER_PIPELINE_DESCRIPTOR = 9,
    ISO_MTL_RENDER_PIPELINE_COLOR_ATTACHMENT_DESCRIPTOR = 10,
    ISO_MTL_RENDER_PASS_DESCRIPTOR = 11,
    ISO_MTL_RENDER_PASS_COLOR_ATTACHMENT_DESCRIPTOR = 12,
    ISO_MTL_RENDER_PASS_DEPTH_ATTACHMENT_DESCRIPTOR = 13,
    ISO_MTL_RENDER_PASS_STENCIL_ATTACHMENT_DESCRIPTOR = 14,
    ISO_MTL_COMMAND_BUFFER_DESCRIPTOR = 15,
    ISO_MTL_FUNCTION_CONSTANT_VALUES = 16,
} IsoMTLKind;

/// A new descriptor of `kind`, its defaults Metal's (+1).
IsoObject isomer_mtl_descriptor_new(int kind);
/// A 2D texture's descriptor (+1), as `texture2DDescriptor` makes it.
IsoObject isomer_mtl_texture_descriptor_2d(uint64_t pixelFormat, uint64_t width, uint64_t height, bool mipmapped);
/// A descriptor's copy (+1).
IsoObject isomer_mtl_descriptor_copy(IsoObject descriptor);

/// Element `index` of a descriptor array (a vertex descriptor's attributes
/// or layouts, a pipeline's or a pass's color attachments), +0: made the
/// first time it's asked for, as Metal's are.
IsoObject isomer_mtl_array_object(IsoObject array, uint64_t index);
void isomer_mtl_array_set_object(IsoObject array, IsoObject object, uint64_t index);

typedef enum IsoMTLProperty {
    // Any object that has them (a resource, a queue, a buffer, an encoder,
    // a library, a function, a state, a descriptor with a label).
    ISO_MTL_LABEL = 1,                  // string
    ISO_MTL_DEVICE = 2,                 // object

    // The device.
    ISO_MTL_DEVICE_NAME = 10,           // string
    ISO_MTL_DEVICE_MAX_BUFFER_LENGTH = 11,
    ISO_MTL_DEVICE_HAS_UNIFIED_MEMORY = 12,
    ISO_MTL_DEVICE_REGISTRY_ID = 13,
    ISO_MTL_DEVICE_CURRENT_ALLOCATED_SIZE = 14,

    // Resources, buffers, textures.
    ISO_MTL_RESOURCE_STORAGE_MODE = 20,
    ISO_MTL_RESOURCE_CPU_CACHE_MODE = 21,
    ISO_MTL_RESOURCE_HAZARD_TRACKING_MODE = 22,
    ISO_MTL_RESOURCE_OPTIONS = 23,
    ISO_MTL_RESOURCE_ALLOCATED_SIZE = 24,
    ISO_MTL_BUFFER_LENGTH = 30,
    ISO_MTL_TEXTURE_TYPE = 40,
    ISO_MTL_TEXTURE_PIXEL_FORMAT = 41,
    ISO_MTL_TEXTURE_WIDTH = 42,
    ISO_MTL_TEXTURE_HEIGHT = 43,
    ISO_MTL_TEXTURE_DEPTH = 44,
    ISO_MTL_TEXTURE_MIPMAP_LEVEL_COUNT = 45,
    ISO_MTL_TEXTURE_SAMPLE_COUNT = 46,
    ISO_MTL_TEXTURE_ARRAY_LENGTH = 47,
    ISO_MTL_TEXTURE_USAGE = 48,
    ISO_MTL_TEXTURE_FRAMEBUFFER_ONLY = 49,

    // Functions, command buffers, states.
    ISO_MTL_FUNCTION_NAME = 60,         // string
    ISO_MTL_FUNCTION_TYPE = 61,
    ISO_MTL_COMMAND_BUFFER_STATUS = 70,
    ISO_MTL_COMMAND_BUFFER_ERROR = 71,  // object (an error)
    ISO_MTL_COMMAND_BUFFER_COMMAND_QUEUE = 72, // object
    ISO_MTL_PIPELINE_MAX_TOTAL_THREADS_PER_THREADGROUP = 80,

    // A texture descriptor.
    ISO_MTL_TD_TEXTURE_TYPE = 100,
    ISO_MTL_TD_PIXEL_FORMAT = 101,
    ISO_MTL_TD_WIDTH = 102,
    ISO_MTL_TD_HEIGHT = 103,
    ISO_MTL_TD_DEPTH = 104,
    ISO_MTL_TD_MIPMAP_LEVEL_COUNT = 105,
    ISO_MTL_TD_SAMPLE_COUNT = 106,
    ISO_MTL_TD_ARRAY_LENGTH = 107,
    ISO_MTL_TD_RESOURCE_OPTIONS = 108,
    ISO_MTL_TD_CPU_CACHE_MODE = 109,
    ISO_MTL_TD_STORAGE_MODE = 110,
    ISO_MTL_TD_HAZARD_TRACKING_MODE = 111,
    ISO_MTL_TD_USAGE = 112,
    ISO_MTL_TD_ALLOW_GPU_OPTIMIZED_CONTENTS = 113,

    // A sampler descriptor.
    ISO_MTL_SD_MIN_FILTER = 200,
    ISO_MTL_SD_MAG_FILTER = 201,
    ISO_MTL_SD_MIP_FILTER = 202,
    ISO_MTL_SD_MAX_ANISOTROPY = 203,
    ISO_MTL_SD_S_ADDRESS_MODE = 204,
    ISO_MTL_SD_T_ADDRESS_MODE = 205,
    ISO_MTL_SD_R_ADDRESS_MODE = 206,
    ISO_MTL_SD_BORDER_COLOR = 207,
    ISO_MTL_SD_NORMALIZED_COORDINATES = 208,
    ISO_MTL_SD_LOD_MIN_CLAMP = 209,     // double
    ISO_MTL_SD_LOD_MAX_CLAMP = 210,     // double
    ISO_MTL_SD_LOD_AVERAGE = 211,
    ISO_MTL_SD_COMPARE_FUNCTION = 212,
    ISO_MTL_SD_SUPPORT_ARGUMENT_BUFFERS = 213,

    // A stencil descriptor, a depth-stencil descriptor.
    ISO_MTL_STD_COMPARE_FUNCTION = 300,
    ISO_MTL_STD_STENCIL_FAILURE_OPERATION = 301,
    ISO_MTL_STD_DEPTH_FAILURE_OPERATION = 302,
    ISO_MTL_STD_DEPTH_STENCIL_PASS_OPERATION = 303,
    ISO_MTL_STD_READ_MASK = 304,
    ISO_MTL_STD_WRITE_MASK = 305,
    ISO_MTL_DSD_DEPTH_COMPARE_FUNCTION = 310,
    ISO_MTL_DSD_DEPTH_WRITE_ENABLED = 311,
    ISO_MTL_DSD_FRONT_FACE_STENCIL = 312, // object
    ISO_MTL_DSD_BACK_FACE_STENCIL = 313,  // object

    // Compile options.
    ISO_MTL_CO_FAST_MATH_ENABLED = 400,
    ISO_MTL_CO_LANGUAGE_VERSION = 401,
    ISO_MTL_CO_MATH_MODE = 402,
    ISO_MTL_CO_PRESERVE_INVARIANCE = 403,

    // A vertex descriptor and its elements.
    ISO_MTL_VD_ATTRIBUTES = 500,        // object (an array)
    ISO_MTL_VD_LAYOUTS = 501,           // object (an array)
    ISO_MTL_VAD_FORMAT = 510,
    ISO_MTL_VAD_OFFSET = 511,
    ISO_MTL_VAD_BUFFER_INDEX = 512,
    ISO_MTL_VBLD_STRIDE = 520,
    ISO_MTL_VBLD_STEP_FUNCTION = 521,
    ISO_MTL_VBLD_STEP_RATE = 522,

    // A render pipeline descriptor and its color attachments.
    ISO_MTL_RPD_VERTEX_FUNCTION = 600,  // object
    ISO_MTL_RPD_FRAGMENT_FUNCTION = 601, // object
    ISO_MTL_RPD_VERTEX_DESCRIPTOR = 602, // object
    ISO_MTL_RPD_COLOR_ATTACHMENTS = 603, // object (an array)
    ISO_MTL_RPD_DEPTH_ATTACHMENT_PIXEL_FORMAT = 604,
    ISO_MTL_RPD_STENCIL_ATTACHMENT_PIXEL_FORMAT = 605,
    ISO_MTL_RPD_RASTER_SAMPLE_COUNT = 606,
    ISO_MTL_RPD_ALPHA_TO_COVERAGE_ENABLED = 607,
    ISO_MTL_RPD_ALPHA_TO_ONE_ENABLED = 608,
    ISO_MTL_RPD_RASTERIZATION_ENABLED = 609,
    ISO_MTL_RPD_INPUT_PRIMITIVE_TOPOLOGY = 610,
    ISO_MTL_RPCAD_PIXEL_FORMAT = 620,
    ISO_MTL_RPCAD_BLENDING_ENABLED = 621,
    ISO_MTL_RPCAD_SOURCE_RGB_BLEND_FACTOR = 622,
    ISO_MTL_RPCAD_DESTINATION_RGB_BLEND_FACTOR = 623,
    ISO_MTL_RPCAD_RGB_BLEND_OPERATION = 624,
    ISO_MTL_RPCAD_SOURCE_ALPHA_BLEND_FACTOR = 625,
    ISO_MTL_RPCAD_DESTINATION_ALPHA_BLEND_FACTOR = 626,
    ISO_MTL_RPCAD_ALPHA_BLEND_OPERATION = 627,
    ISO_MTL_RPCAD_WRITE_MASK = 628,

    // A render pass descriptor and its attachments.
    ISO_MTL_RPASS_COLOR_ATTACHMENTS = 700, // object (an array)
    ISO_MTL_RPASS_DEPTH_ATTACHMENT = 701,   // object
    ISO_MTL_RPASS_STENCIL_ATTACHMENT = 702, // object
    ISO_MTL_RPASS_VISIBILITY_RESULT_BUFFER = 703, // object
    ISO_MTL_RPASS_RENDER_TARGET_WIDTH = 704,
    ISO_MTL_RPASS_RENDER_TARGET_HEIGHT = 705,
    ISO_MTL_RPASS_RENDER_TARGET_ARRAY_LENGTH = 706,
    ISO_MTL_RPASS_DEFAULT_RASTER_SAMPLE_COUNT = 707,
    ISO_MTL_RPA_TEXTURE = 710,          // object
    ISO_MTL_RPA_LEVEL = 711,
    ISO_MTL_RPA_SLICE = 712,
    ISO_MTL_RPA_DEPTH_PLANE = 713,
    ISO_MTL_RPA_RESOLVE_TEXTURE = 714,  // object
    ISO_MTL_RPA_RESOLVE_LEVEL = 715,
    ISO_MTL_RPA_RESOLVE_SLICE = 716,
    ISO_MTL_RPA_RESOLVE_DEPTH_PLANE = 717,
    ISO_MTL_RPA_LOAD_ACTION = 718,
    ISO_MTL_RPA_STORE_ACTION = 719,
    ISO_MTL_RPA_CLEAR_RED = 720,        // double (a color attachment's clear color)
    ISO_MTL_RPA_CLEAR_GREEN = 721,      // double
    ISO_MTL_RPA_CLEAR_BLUE = 722,       // double
    ISO_MTL_RPA_CLEAR_ALPHA = 723,      // double
    ISO_MTL_RPA_CLEAR_DEPTH = 724,      // double (a depth attachment's)
    ISO_MTL_RPA_CLEAR_STENCIL = 725,    // (a stencil attachment's)

    // A command buffer descriptor.
    ISO_MTL_CBD_RETAINED_REFERENCES = 800,
    ISO_MTL_CBD_ERROR_OPTIONS = 801,
} IsoMTLProperty;

/// Integer, boolean and enum properties (enums as Metal's raw values).
int64_t isomer_mtl_get_int(IsoObject object, int property);
void isomer_mtl_set_int(IsoObject object, int property, int64_t value);
double isomer_mtl_get_double(IsoObject object, int property);
void isomer_mtl_set_double(IsoObject object, int property, double value);
/// Object and string properties: got +0 (a string made on the fly
/// autoreleased), set retained by the receiver (NULL clears).
IsoObject isomer_mtl_get_object(IsoObject object, int property);
void isomer_mtl_set_object(IsoObject object, int property, IsoObject value);

// MARK: Drawables and layers (QuartzCore: CA::MetalLayer, CA::MetalDrawable)

/// A layer with no surface (+1): it gives no drawables until bound to one
/// (`isomer_metal_layer_for_surface` makes bound ones).
IsoObject isomer_ca_metal_layer_create(void);
/// Owned by the layer (+0).
IsoObject isomer_ca_metal_layer_device(IsoObject layer);
void isomer_ca_metal_layer_set_device(IsoObject layer, IsoObject device);
uint64_t isomer_ca_metal_layer_pixel_format(IsoObject layer);
void isomer_ca_metal_layer_set_pixel_format(IsoObject layer, uint64_t format);
bool isomer_ca_metal_layer_framebuffer_only(IsoObject layer);
void isomer_ca_metal_layer_set_framebuffer_only(IsoObject layer, bool framebufferOnly);
void isomer_ca_metal_layer_drawable_size(IsoObject layer, double *width, double *height);
void isomer_ca_metal_layer_set_drawable_size(IsoObject layer, double width, double height);
/// The surface's next drawable (autoreleased), or NULL at once when none is
/// free (it never waits: docs/metal_surfaces.md).
IsoObject isomer_ca_metal_layer_next_drawable(IsoObject layer);
/// Owned by the drawable (+0).
IsoObject isomer_ca_metal_drawable_texture(IsoObject drawable);
IsoObject isomer_ca_metal_drawable_layer(IsoObject drawable);

/// MTL::Drawable: presented by a command buffer, or by itself (a command
/// buffer of its own). A present at or after a time is shown with the next
/// display frame, as every present is (docs/metal_surfaces.md).
void isomer_mtl_drawable_present(IsoObject drawable);
void isomer_mtl_drawable_present_at_time(IsoObject drawable, double presentationTime);
void isomer_mtl_drawable_present_after_minimum_duration(IsoObject drawable, double duration);
uint64_t isomer_mtl_drawable_id(IsoObject drawable);
/// When it was presented, on CACurrentMediaTime's clock (0 until then).
double isomer_mtl_drawable_presented_time(IsoObject drawable);
/// Before the buffer is committed; after, it is refused (and logged).
void isomer_mtl_command_buffer_present_drawable(IsoObject buffer, IsoObject drawable);
void isomer_mtl_command_buffer_present_drawable_at_time(IsoObject buffer, IsoObject drawable,
                                                        double presentationTime);
void isomer_mtl_command_buffer_present_drawable_after_minimum_duration(IsoObject buffer, IsoObject drawable,
                                                                       double duration);

// MARK: Isomer's own: surfaces, display links and input
//
// metal-cpp has no display link or input: these are Isomer's, for C and
// C++ that draws outside SwiftUI (include/Isomer/IsomerSurface.hpp wraps
// them). Called and calling back on the main thread.

/// A layer bound to the host's surface `surface` (+1): a page's canvas
/// (1, or what `metalHost.addSurface` numbered), an Android view's.
IsoObject isomer_metal_layer_for_surface(int32_t surface);

/// A display frame: render into `drawable` (+0, valid during the call;
/// retain it to keep it) and present it. Timestamps in seconds, on
/// CACurrentMediaTime's clock.
typedef void (*IsoDisplayLinkCallback)(void *context, IsoObject drawable, double targetTimestamp,
                                       double targetPresentationTimestamp);
/// A display link of `layer`, started (+1): `callback` once a display frame
/// a drawable is free for. Released, or invalidated, it stops. NULL for a
/// NULL `callback` (or layer).
IsoObject isomer_display_link_create(IsoObject layer, IsoDisplayLinkCallback callback, void *context);
void isomer_display_link_set_paused(IsoObject link, bool paused);
/// At most `maximum` frames a second (0: the display's rate).
void isomer_display_link_set_preferred_frame_rate(IsoObject link, float maximum);
/// Stops it for good; its callback isn't called again.
void isomer_display_link_invalidate(IsoObject link);

typedef enum IsoSurfaceEventKind {
    ISO_SURFACE_EVENT_POINTER = 0,
    ISO_SURFACE_EVENT_WHEEL = 1,
} IsoSurfaceEventKind;

/// A surface's input event (IsomerSurfaceInput's): locations in points from
/// its top left.
typedef struct IsoSurfaceEvent {
    int32_t kind;          // IsoSurfaceEventKind
    int32_t phase;         // pointer: 0 began, 1 moved, 2 ended, 3 cancelled
    int32_t id;            // pointer: the same from began to ended
    int32_t pointerKind;   // pointer: 0 mouse, 1 touch, 2 pen
    int32_t buttons;       // pointer: a mouse's held buttons (1, 2, 4)
    int32_t modifiers;     // 1 shift, 2 control, 4 option, 8 command
    int32_t coalesced;     // pointer: how many moves this one stands for
    double x, y;
    double pressure;       // pointer: 0 to 1
    double deltaX, deltaY; // wheel: points (a pinch is a wheel with control)
} IsoSurfaceEvent;

typedef void (*IsoSurfaceEventCallback)(void *context, const IsoSurfaceEvent *event);
/// Called once a handler's `context` is no longer used: the handler was
/// replaced or removed, or its surface was (removeSurface).
typedef void (*IsoSurfaceEventRelease)(void *context);
/// Sets `surface`'s input handler (NULL `callback`: none). The host takes
/// the surface's input only while it has one. `release` (may be NULL) is
/// called with `context` when the handler goes, also from inside the
/// handler's own call (after it returns).
void isomer_surface_set_event_handler(int32_t surface, IsoSurfaceEventCallback callback, void *context,
                                      IsoSurfaceEventRelease release);

#ifdef __cplusplus
}
#endif

#endif // ISOMER_METAL_C_H
