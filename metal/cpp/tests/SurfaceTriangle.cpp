// C++ drawing on a host's surface with metal-cpp's API, as a map renderer
// does: a layer bound to the surface (Isomer::layerForSurface), a triangle
// rendered into its drawable each display frame (Isomer::DisplayLink) and
// presented with MTL::CommandBuffer::presentDrawable, and the surface's
// input through Isomer::setSurfaceEventHandler.

#include "SurfaceTriangle.h"

#include <Foundation/Foundation.hpp>
#include <Isomer/IsomerSurface.hpp>
#include <Metal/Metal.hpp>
#include <QuartzCore/QuartzCore.hpp>

#include <cstdio>
#include <memory>

static const char *kShaders = R"(
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
};

vertex VertexOut triangle_vertex(uint id [[vertex_id]], constant float2 *positions [[buffer(0)]]) {
    VertexOut out;
    out.position = float4(positions[id], 0, 1);
    return out;
}

fragment float4 triangle_fragment(VertexOut in [[stage_in]]) {
    return float4(1, 0.5, 0, 1);
}
)";

namespace {
struct Surface {
    NS::SharedPtr<MTL::Device> device;
    NS::SharedPtr<MTL::CommandQueue> queue;
    NS::SharedPtr<MTL::RenderPipelineState> pipeline;
    NS::SharedPtr<MTL::Buffer> positions;
    NS::SharedPtr<CA::MetalLayer> layer;
    std::unique_ptr<Isomer::DisplayLink> link;
    int frames = 0;
    int events = 0;
    char last[96] = "";
};
Surface *current = nullptr;
char state[160];
} // namespace

const char *isomer_metal_cpp_surface_start(int32_t surfaceID) {
    static char failure[256];
    NS::AutoreleasePool *pool = NS::AutoreleasePool::alloc()->init();
    auto *surface = new Surface();
    surface->device = NS::TransferPtr(MTL::CreateSystemDefaultDevice());
    if (!surface->device) {
        pool->release();
        return "no device";
    }
    surface->queue = NS::TransferPtr(surface->device->newCommandQueue());
    NS::Error *error = nullptr;
    NS::SharedPtr<MTL::Library> library = NS::TransferPtr(
        surface->device->newLibrary(NS::String::string(kShaders, NS::UTF8StringEncoding), nullptr, &error));
    if (!library) {
        std::snprintf(failure, sizeof failure, "newLibrary: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        pool->release();
        return failure;
    }
    NS::SharedPtr<MTL::Function> vertex = NS::TransferPtr(library->newFunction(MTLSTR("triangle_vertex")));
    NS::SharedPtr<MTL::Function> fragment = NS::TransferPtr(library->newFunction(MTLSTR("triangle_fragment")));
    MTL::RenderPipelineDescriptor *descriptor = MTL::RenderPipelineDescriptor::alloc()->init();
    descriptor->setVertexFunction(vertex.get());
    descriptor->setFragmentFunction(fragment.get());
    descriptor->colorAttachments()->object(0)->setPixelFormat(MTL::PixelFormatBGRA8Unorm);
    surface->pipeline = NS::TransferPtr(surface->device->newRenderPipelineState(descriptor, &error));
    descriptor->release();
    if (!surface->pipeline) {
        std::snprintf(failure, sizeof failure, "newRenderPipelineState: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        pool->release();
        return failure;
    }
    const float positions[] = {-0.8f, -0.8f, 0.8f, -0.8f, 0.0f, 0.8f};
    surface->positions = NS::TransferPtr(
        surface->device->newBuffer(positions, sizeof positions, MTL::ResourceStorageModeShared));

    surface->layer = NS::TransferPtr(Isomer::layerForSurface(surfaceID));
    surface->layer->setDevice(surface->device.get());
    surface->layer->setPixelFormat(MTL::PixelFormatBGRA8Unorm);

    surface->link = std::make_unique<Isomer::DisplayLink>(
        surface->layer.get(), [surface](CA::MetalDrawable *drawable, double, double) {
            NS::AutoreleasePool *framePool = NS::AutoreleasePool::alloc()->init();
            MTL::RenderPassDescriptor *pass = MTL::RenderPassDescriptor::renderPassDescriptor();
            MTL::RenderPassColorAttachmentDescriptor *color = pass->colorAttachments()->object(0);
            color->setTexture(drawable->texture());
            color->setLoadAction(MTL::LoadActionClear);
            color->setStoreAction(MTL::StoreActionStore);
            color->setClearColor(MTL::ClearColor::Make(0, 0, 0.5, 1));
            MTL::CommandBuffer *buffer = surface->queue->commandBuffer();
            MTL::RenderCommandEncoder *encoder = buffer->renderCommandEncoder(pass);
            encoder->setRenderPipelineState(surface->pipeline.get());
            encoder->setVertexBuffer(surface->positions.get(), 0, 0);
            encoder->drawPrimitives(MTL::PrimitiveTypeTriangle, NS::UInteger(0), NS::UInteger(3));
            encoder->endEncoding();
            buffer->presentDrawable(drawable);
            buffer->commit();
            surface->frames += 1;
            framePool->release();
        });

    Isomer::setSurfaceEventHandler(surfaceID, [surface](const IsoSurfaceEvent &event) {
        surface->events += 1;
        std::snprintf(surface->last, sizeof surface->last, "%s %d %d,%d", event.kind == ISO_SURFACE_EVENT_WHEEL ? "wheel" : "pointer",
                      event.phase, int(event.x), int(event.y));
    });
    current = surface;
    pool->release();
    return nullptr;
}

const char *isomer_metal_cpp_surface_state(void) {
    if (!current) return "frames=0 events=0 last=";
    std::snprintf(state, sizeof state, "frames=%d events=%d last=%s", current->frames, current->events, current->last);
    return state;
}

void isomer_metal_cpp_surface_stop(void) {
    if (current) current->link->setPaused(true);
}
