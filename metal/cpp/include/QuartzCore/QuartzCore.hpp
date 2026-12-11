// QuartzCore for metal-cpp-style C++ off Apple's platforms: CA::MetalLayer
// and CA::MetalDrawable over Isomer's QuartzCore (metal/quartz_core), as
// metal-cpp's QuartzCore/QuartzCore.hpp declares them, so that C++ written
// against metal-cpp compiles unchanged (docs/metal_surfaces.md).
//
// Provenance: written for Isomer from the public interface of Apple's
// metal-cpp (namespace CA, class and member names, signatures, ownership
// rules); no part of metal-cpp's headers is copied. On Apple's platforms,
// use Apple's metal-cpp.
//
// A layer is bound to a host's surface (a canvas, an Android view) by
// Isomer's own call, Isomer::layerForSurface (Isomer/IsomerSurface.hpp);
// CA::MetalLayer::layer() makes one bound to none, which gives no drawables.

#pragma once

#include "../Metal/Metal.hpp"

// CoreGraphics' size, as metal-cpp's layer takes it (Apple's platforms have
// CoreGraphics; here, the two fields it is).
#ifndef ISOMER_CGSIZE_DEFINED
#define ISOMER_CGSIZE_DEFINED
using CGFloat = double;
struct CGSize {
    CGFloat width = 0;
    CGFloat height = 0;
};
inline CGSize CGSizeMake(CGFloat width, CGFloat height) { return CGSize{width, height}; }
#endif

namespace CA {

class MetalLayer;

/// A frame of a Metal layer: its texture, to render into and present.
class MetalDrawable : public NS::Referencing<MetalDrawable, MTL::Drawable> {
  public:
    MetalLayer *layer() const {
        return static_cast<MetalLayer *>(isomer_ca_metal_drawable_layer(NS::Private::handle(this)));
    }
    MTL::Texture *texture() const {
        return static_cast<MTL::Texture *>(isomer_ca_metal_drawable_texture(NS::Private::handle(this)));
    }
};

/// A layer whose frames are Metal drawables. `nextDrawable()` never waits:
/// it answers nullptr at once when none is free (docs/metal_surfaces.md).
class MetalLayer : public NS::Referencing<MetalLayer> {
  public:
    /// A layer bound to no surface (autoreleased).
    static MetalLayer *layer() {
        return static_cast<MetalLayer *>(isomer_ns_autorelease(isomer_ca_metal_layer_create()));
    }

    MTL::Device *device() const {
        return static_cast<MTL::Device *>(isomer_ca_metal_layer_device(NS::Private::handle(this)));
    }
    void setDevice(MTL::Device *device) {
        isomer_ca_metal_layer_set_device(NS::Private::handle(this), NS::Private::handle(device));
    }
    MTL::PixelFormat pixelFormat() const {
        return MTL::PixelFormat(isomer_ca_metal_layer_pixel_format(NS::Private::handle(this)));
    }
    void setPixelFormat(MTL::PixelFormat format) {
        isomer_ca_metal_layer_set_pixel_format(NS::Private::handle(this), uint64_t(format));
    }
    bool framebufferOnly() const { return isomer_ca_metal_layer_framebuffer_only(NS::Private::handle(this)); }
    void setFramebufferOnly(bool framebufferOnly) {
        isomer_ca_metal_layer_set_framebuffer_only(NS::Private::handle(this), framebufferOnly);
    }
    CGSize drawableSize() const {
        CGSize size;
        isomer_ca_metal_layer_drawable_size(NS::Private::handle(this), &size.width, &size.height);
        return size;
    }
    void setDrawableSize(CGSize size) {
        isomer_ca_metal_layer_set_drawable_size(NS::Private::handle(this), size.width, size.height);
    }
    /// The next drawable (autoreleased), or nullptr when none is free.
    MetalDrawable *nextDrawable() {
        return static_cast<MetalDrawable *>(isomer_ca_metal_layer_next_drawable(NS::Private::handle(this)));
    }
};

} // namespace CA
