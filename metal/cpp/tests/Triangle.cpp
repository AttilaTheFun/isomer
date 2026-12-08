// metal-cpp-style C++, written as it would be against Apple's metal-cpp:
// metal/tests/checks' render check (the left half red over a blue clear)
// through Isomer's metal-cpp-compatible headers.

#include "Triangle.h"

#include <Foundation/Foundation.hpp>
#include <Metal/Metal.hpp>

#include <cstdio>
#include <cstring>

static const char *kShaders = R"(
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position [[attribute(0)]];
    float4 color [[attribute(1)]];
};

struct VertexOut {
    float4 position [[position]];
    float4 color;
};

vertex VertexOut vertex_main(VertexIn in [[stage_in]], constant float2 &offset [[buffer(1)]]) {
    VertexOut out;
    out.position = float4(in.position + offset, 0, 1);
    out.color = in.color;
    return out;
}

fragment float4 fragment_main(VertexOut in [[stage_in]]) {
    return in.color;
}
)";

void isomer_metal_cpp_render_check(uint8_t *pixels, IsomerMetalCppRenderDone done, void *context) {
    static char failure[512];
    NS::AutoreleasePool *pool = NS::AutoreleasePool::alloc()->init();
    auto fail = [&](const char *what) {
        pool->release();
        done(context, what);
    };

    NS::SharedPtr<MTL::Device> device = NS::TransferPtr(MTL::CreateSystemDefaultDevice());
    if (!device) return fail("no device");
    NS::SharedPtr<MTL::CommandQueue> queue = NS::TransferPtr(device->newCommandQueue());

    NS::Error *error = nullptr;
    NS::SharedPtr<MTL::Library> library = NS::TransferPtr(
        device->newLibrary(NS::String::string(kShaders, NS::UTF8StringEncoding), nullptr, &error));
    if (!library) {
        std::snprintf(failure, sizeof failure, "newLibrary: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        return fail(failure);
    }
    NS::SharedPtr<MTL::Function> vertexFunction = NS::TransferPtr(library->newFunction(MTLSTR("vertex_main")));
    NS::SharedPtr<MTL::Function> fragmentFunction = NS::TransferPtr(library->newFunction(MTLSTR("fragment_main")));
    if (!vertexFunction || !fragmentFunction) return fail("newFunction: a function is missing");

    MTL::RenderPipelineDescriptor *descriptor = MTL::RenderPipelineDescriptor::alloc()->init();
    descriptor->setVertexFunction(vertexFunction.get());
    descriptor->setFragmentFunction(fragmentFunction.get());
    descriptor->colorAttachments()->object(0)->setPixelFormat(MTL::PixelFormatRGBA8Unorm);
    MTL::VertexDescriptor *vertexDescriptor = MTL::VertexDescriptor::vertexDescriptor();
    vertexDescriptor->attributes()->object(0)->setFormat(MTL::VertexFormatFloat2);
    vertexDescriptor->attributes()->object(0)->setOffset(0);
    vertexDescriptor->attributes()->object(0)->setBufferIndex(0);
    vertexDescriptor->attributes()->object(1)->setFormat(MTL::VertexFormatFloat4);
    vertexDescriptor->attributes()->object(1)->setOffset(8);
    vertexDescriptor->attributes()->object(1)->setBufferIndex(0);
    vertexDescriptor->layouts()->object(0)->setStride(24);
    descriptor->setVertexDescriptor(vertexDescriptor);
    NS::SharedPtr<MTL::RenderPipelineState> pipeline =
        NS::TransferPtr(device->newRenderPipelineState(descriptor, &error));
    descriptor->release();
    if (!pipeline) {
        std::snprintf(failure, sizeof failure, "newRenderPipelineState: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        return fail(failure);
    }

    // The left half red, over a blue clear.
    const float vertices[] = {
        -1, -1, 1, 0, 0, 1, //
        0,  -1, 1, 0, 0, 1, //
        -1, 1,  1, 0, 0, 1, //
        0,  -1, 1, 0, 0, 1, //
        0,  1,  1, 0, 0, 1, //
        -1, 1,  1, 0, 0, 1, //
    };
    NS::SharedPtr<MTL::Buffer> vertexBuffer =
        NS::TransferPtr(device->newBuffer(vertices, sizeof vertices, MTL::ResourceStorageModeShared));
    MTL::TextureDescriptor *textureDescriptor =
        MTL::TextureDescriptor::texture2DDescriptor(MTL::PixelFormatRGBA8Unorm, 64, 64, false);
    textureDescriptor->setUsage(MTL::TextureUsageRenderTarget | MTL::TextureUsageShaderRead);
    NS::SharedPtr<MTL::Texture> target = NS::TransferPtr(device->newTexture(textureDescriptor));

    MTL::RenderPassDescriptor *pass = MTL::RenderPassDescriptor::renderPassDescriptor();
    MTL::RenderPassColorAttachmentDescriptor *color = pass->colorAttachments()->object(0);
    color->setTexture(target.get());
    color->setLoadAction(MTL::LoadActionClear);
    color->setStoreAction(MTL::StoreActionStore);
    color->setClearColor(MTL::ClearColor::Make(0, 0, 1, 1));

    MTL::CommandBuffer *commandBuffer = queue->commandBuffer();
    MTL::RenderCommandEncoder *encoder = commandBuffer->renderCommandEncoder(pass);
    encoder->setRenderPipelineState(pipeline.get());
    encoder->setVertexBuffer(vertexBuffer.get(), 0, 0);
    const float offset[2] = {0, 0};
    encoder->setVertexBytes(offset, sizeof offset, 1);
    encoder->drawPrimitives(MTL::PrimitiveTypeTriangle, NS::UInteger(0), NS::UInteger(6));
    encoder->endEncoding();
    MTL::BlitCommandEncoder *blit = commandBuffer->blitCommandEncoder();
    blit->synchronizeResource(target.get());
    blit->endEncoding();

    // The frame read back once it completes. The handler holds the target
    // and the buffer until it runs (it is freed after).
    NS::SharedPtr<MTL::CommandBuffer> retainedBuffer = NS::RetainPtr(commandBuffer);
    commandBuffer->addCompletedHandler([target, retainedBuffer, pixels, done, context](MTL::CommandBuffer *buffer) {
        if (buffer->status() != MTL::CommandBufferStatusCompleted) {
            done(context, "the command buffer didn't complete");
            return;
        }
        target->getBytes(pixels, 64 * 4, MTL::Region::Make2D(0, 0, 64, 64), 0);
        done(context, nullptr);
    });
    // No waitUntilCompleted(): WebGPU can't wait; the handler reads the frame.
    commandBuffer->commit();
    pool->release();
}

const char *isomer_metal_cpp_ownership_check(void) {
    NS::AutoreleasePool *pool = NS::AutoreleasePool::alloc()->init();
    NS::AutoreleasePool *inner = nullptr;
    MTL::Device *device = nullptr;
    MTL::Buffer *buffer = nullptr;
    NS::UInteger extra = 0;  // the buffer's references this check added and holds
    // Every path out releases what the check holds and its pools (innermost
    // first), so that a failure leaves the process-wide pool stack as it
    // was for the checks after it.
    auto finish = [&](const char *failure) -> const char * {
        if (inner) inner->release();
        for (; extra > 0; --extra) buffer->release();
        if (buffer) buffer->release();
        if (device) device->release();
        pool->release();
        return failure;
    };

    device = MTL::CreateSystemDefaultDevice();
    if (!device) return finish("no device");
    buffer = device->newBuffer(16, MTL::ResourceStorageModeShared);
    // Counts relative to the new buffer's: Isomer's Metal may hold
    // references of its own.
    const NS::UInteger base = buffer->retainCount();
    buffer->retain();
    ++extra;
    if (buffer->retainCount() != base + 1) return finish("retain didn't count");
    {
        NS::SharedPtr<MTL::Buffer> shared = NS::RetainPtr(buffer);
        if (buffer->retainCount() != base + 2) return finish("RetainPtr didn't retain");
        NS::SharedPtr<MTL::Buffer> copy = shared;
        if (buffer->retainCount() != base + 3) return finish("a SharedPtr's copy didn't retain");
    }
    if (buffer->retainCount() != base + 1) return finish("SharedPtrs didn't release as they went");

    // Autoreleased into an inner pool: released when it drains.
    inner = NS::AutoreleasePool::alloc()->init();
    buffer->retain()->autorelease();
    if (buffer->retainCount() != base + 2) return finish("autorelease released at once");
    inner->release();
    inner = nullptr;
    if (buffer->retainCount() != base + 1) return finish("draining a pool didn't release what it held");

    NS::String *name = NS::String::string("a label", NS::UTF8StringEncoding);
    buffer->setLabel(name);
    if (!buffer->label() || std::strcmp(buffer->label()->utf8String(), "a label") != 0) {
        return finish("a label didn't round-trip");
    }
    if (NS::String::string(nullptr, NS::UTF8StringEncoding) != nullptr) return finish("a string of nullptr isn't nullptr");
    return finish(nullptr);
}
