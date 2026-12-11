// Isomer's own, for C++ that draws outside SwiftUI with metal-cpp's API: a
// layer bound to a host's surface, a display link (metal-cpp has none; Swift
// has CAMetalDisplayLink), and a surface's pointer and wheel input. Over the
// C entries in IsomerMetalC.h; docs/metal_surfaces.md.
//
//   CA::MetalLayer *layer = Isomer::layerForSurface(1);   // +1
//   layer->setDevice(device);
//   auto *link = new Isomer::DisplayLink(layer, [&](CA::MetalDrawable *drawable, double target, double present) {
//       ... render into drawable->texture(), commandBuffer->presentDrawable(drawable) ...
//   });
//   Isomer::setSurfaceEventHandler(1, [&](const IsoSurfaceEvent &event) { ... });

#pragma once

#include <functional>
#include <memory>

#include "../QuartzCore/QuartzCore.hpp"

namespace Isomer {

/// A layer bound to the host's surface `surface` (+1): a page's canvas (1,
/// or what `metalHost.addSurface` numbered), an Android view's.
inline CA::MetalLayer *layerForSurface(int32_t surface) {
    return static_cast<CA::MetalLayer *>(isomer_metal_layer_for_surface(surface));
}

/// Calls `frame` once a display frame a drawable of `layer` is free for, on
/// the main thread, until it is destroyed or invalidated.
class DisplayLink {
  public:
    using Frame = std::function<void(CA::MetalDrawable *drawable, double targetTimestamp,
                                     double targetPresentationTimestamp)>;

    DisplayLink(CA::MetalLayer *layer, Frame frame)
        : frame_(new std::shared_ptr<Frame>(std::make_shared<Frame>(std::move(frame)))) {
        link_ = isomer_display_link_create(NS::Private::handle(layer), &DisplayLink::call, frame_);
    }
    /// It may be destroyed from inside its own function (a link that resets
    /// itself when done): the running function lives until it returns.
    ~DisplayLink() {
        if (link_) {
            isomer_display_link_invalidate(link_);
            isomer_ns_release(link_);
        }
        delete frame_;
    }
    DisplayLink(const DisplayLink &) = delete;
    DisplayLink &operator=(const DisplayLink &) = delete;

    void setPaused(bool paused) { isomer_display_link_set_paused(link_, paused); }
    /// At most `maximum` frames a second (0: the display's rate).
    void setPreferredFrameRate(float maximum) { isomer_display_link_set_preferred_frame_rate(link_, maximum); }
    void invalidate() { isomer_display_link_invalidate(link_); }

  private:
    static void call(void *context, IsoObject drawable, double target, double present) {
        // A reference of its own for the call, so the link can go meanwhile.
        std::shared_ptr<Frame> frame = *static_cast<std::shared_ptr<Frame> *>(context);
        (*frame)(static_cast<CA::MetalDrawable *>(drawable), target, present);
    }

    std::shared_ptr<Frame> *frame_;
    IsoObject link_ = nullptr;
};

using SurfaceEventHandler = std::function<void(const IsoSurfaceEvent &event)>;

namespace Private {
using HandlerBox = std::shared_ptr<SurfaceEventHandler>;
inline void callHandler(void *context, const IsoSurfaceEvent *event) {
    // A reference of its own for the call, so the handler can be replaced
    // or removed from inside itself (on a pointer's end, say).
    HandlerBox handler = *static_cast<HandlerBox *>(context);
    (*handler)(*event);
}
inline void releaseHandler(void *context) { delete static_cast<HandlerBox *>(context); }
} // namespace Private

/// Sets `surface`'s input handler (an empty one: none). The host takes the
/// surface's input only while it has one. The host owns it from then on: it
/// goes when replaced, removed, or when the surface is (removeSurface).
inline void setSurfaceEventHandler(int32_t surface, SurfaceEventHandler handler) {
    if (!handler) {
        isomer_surface_set_event_handler(surface, nullptr, nullptr, nullptr);
        return;
    }
    auto *box = new Private::HandlerBox(std::make_shared<SurfaceEventHandler>(std::move(handler)));
    isomer_surface_set_event_handler(surface, &Private::callHandler, box, &Private::releaseHandler);
}

} // namespace Isomer
