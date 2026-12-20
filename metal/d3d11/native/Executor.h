#pragma once

#include <stdint.h>

// One handle per Metal backend. Resource IDs belong to that backend only.
// Operations return HRESULT. Dimensions and offsets are in pixels and bytes.
struct IsoD3D;
extern "C" {
IsoD3D* iso_d3d_create(void* hwnd, int32_t forceWarp);
void iso_d3d_release(IsoD3D*);
void iso_d3d_destroy(IsoD3D*, int32_t id);
int32_t iso_d3d_shader(IsoD3D*, int32_t id, int32_t stage, const char* source, int32_t length);
int32_t iso_d3d_pipeline(IsoD3D*, int32_t id, int32_t vs, int32_t ps, int32_t blend);
int32_t iso_d3d_use(IsoD3D*, int32_t id);
int32_t iso_d3d_buffer(IsoD3D*, int32_t id, const void* bytes, int32_t length);
int32_t iso_d3d_storage(IsoD3D*, int32_t stage, int32_t slot, int32_t id, int32_t offset);
int32_t iso_d3d_constant(IsoD3D*, int32_t stage, int32_t slot, const void* bytes, int32_t length);
int32_t iso_d3d_texture(IsoD3D*, int32_t id, int32_t width, int32_t height, int32_t format);
int32_t iso_d3d_write(IsoD3D*, int32_t id, int32_t x, int32_t y, int32_t width, int32_t height,
                      int32_t pitch, const void* bytes, int32_t length);
int32_t iso_d3d_sample(IsoD3D*, int32_t stage, int32_t slot, int32_t id);
int32_t iso_d3d_sampler(IsoD3D*, int32_t stage, int32_t slot);
int32_t iso_d3d_begin(IsoD3D*, int32_t id, int32_t width, int32_t height, int32_t clear,
                      float r, float g, float b, float a);
void iso_d3d_viewport(IsoD3D*, float x, float y, float width, float height, float nearZ, float farZ);
void iso_d3d_scissor(IsoD3D*, int32_t x, int32_t y, int32_t right, int32_t bottom);
void iso_d3d_draw(IsoD3D*, int32_t start, int32_t count, int32_t instances, int32_t base);
void iso_d3d_end(IsoD3D*);
int32_t iso_d3d_read(IsoD3D*, int32_t id, void* bytes, int32_t length);
int32_t iso_d3d_present(IsoD3D*, int32_t id);
int32_t iso_d3d_finish(IsoD3D*);
}
