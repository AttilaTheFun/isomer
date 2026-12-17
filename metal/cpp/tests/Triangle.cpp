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

// Function constants, given when the function is made: `useVertexColor`
// by index (true: the vertices' red is drawn; green would mean false) and
// `brightness` by name (1: full red; a value lost or misread draws a
// darker red, or fails for want of a value); a half vector `mask` (by
// index) and a float vector `gain` (by name), both all ones, multiply it:
// a half or a vector misread changes the red too.
constant bool useVertexColor [[function_constant(0)]];
constant float brightness [[function_constant(1)]];
constant half4 mask [[function_constant(2)]];
constant float3 gain [[function_constant(3)]];
// Of a type Isomer doesn't take, and unused: no error.
constant short unused [[function_constant(4)]];

fragment float4 fragment_main(VertexOut in [[stage_in]]) {
    if (useVertexColor) {
        return float4(in.color.rgb * brightness * float3(mask.rgb) * gain, in.color.a * float(mask.a));
    }
    return float4(0, 1, 0, 1);
}
)";

/// The fragment function specialized with `useVertexColor` (by index) and
/// `brightness` (by name, where `withBrightness`) (+1).
static MTL::Function *makeFragment(MTL::Library *library, bool useVertexColor, bool withBrightness,
                                   NS::Error **error) {
    MTL::FunctionConstantValues *constants = MTL::FunctionConstantValues::alloc()->init();
    constants->setConstantValue(&useVertexColor, MTL::DataTypeBool, NS::UInteger(0));
    const float brightness = 1;
    if (withBrightness) constants->setConstantValue(&brightness, MTL::DataTypeFloat, MTLSTR("brightness"));
    const uint16_t mask[4] = {0x3c00, 0x3c00, 0x3c00, 0x3c00};  // half 1.0
    constants->setConstantValue(mask, MTL::DataTypeHalf4, NS::UInteger(2));
    const float gain[4] = {1, 1, 1, 0};  // a float3 takes a float4's room
    constants->setConstantValue(gain, MTL::DataTypeFloat3, MTLSTR("gain"));
    MTL::Function *function = library->newFunction(MTLSTR("fragment_main"), constants, error);
    constants->release();
    return function;
}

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
    NS::SharedPtr<MTL::Function> fragmentFunction = NS::TransferPtr(makeFragment(library.get(), true, true, &error));
    if (!vertexFunction) return fail("newFunction: vertex_main is missing");
    if (!fragmentFunction) {
        std::snprintf(failure, sizeof failure, "newFunction(constantValues): %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        return fail(failure);
    }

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

const char *isomer_metal_cpp_function_constant_check(void) {
    static char failure[512];
    NS::AutoreleasePool *pool = NS::AutoreleasePool::alloc()->init();
    auto finish = [&](const char *what) -> const char * {
        pool->release();
        return what;
    };
    // Whether `error` says `expected`.
    auto says = [](NS::Error *error, const char *expected) {
        return error && std::strstr(error->localizedDescription()->utf8String(), expected) != nullptr;
    };

    NS::SharedPtr<MTL::Device> device = NS::TransferPtr(MTL::CreateSystemDefaultDevice());
    if (!device) return finish("no device");
    NS::Error *error = nullptr;
    NS::SharedPtr<MTL::Library> library = NS::TransferPtr(
        device->newLibrary(NS::String::string(kShaders, NS::UTF8StringEncoding), nullptr, &error));
    if (!library) return finish("newLibrary failed");

    // Without the constant's value: a function, but no pipeline from it.
    NS::SharedPtr<MTL::Function> vertexFunction = NS::TransferPtr(library->newFunction(MTLSTR("vertex_main")));
    NS::SharedPtr<MTL::Function> unspecialized = NS::TransferPtr(library->newFunction(MTLSTR("fragment_main")));
    if (!vertexFunction || !unspecialized) return finish("newFunction(name) answered nullptr");
    MTL::RenderPipelineDescriptor *descriptor = MTL::RenderPipelineDescriptor::alloc()->init();
    descriptor->setVertexFunction(vertexFunction.get());
    descriptor->setFragmentFunction(unspecialized.get());
    descriptor->colorAttachments()->object(0)->setPixelFormat(MTL::PixelFormatRGBA8Unorm);
    error = nullptr;
    MTL::RenderPipelineState *pipeline = device->newRenderPipelineState(descriptor, &error);
    descriptor->release();
    if (pipeline) {
        pipeline->release();
        return finish("a pipeline was made with a function missing its constant's value");
    }
    if (!says(error, "useVertexColor")) {
        std::snprintf(failure, sizeof failure, "the unspecialized pipeline's error doesn't name the constant: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        return finish(failure);
    }

    // A value of the wrong type, and one of a type Isomer doesn't take.
    MTL::FunctionConstantValues *constants = MTL::FunctionConstantValues::alloc()->init();
    const int32_t one = 1;
    constants->setConstantValue(&one, MTL::DataTypeInt, NS::UInteger(0));
    error = nullptr;
    MTL::Function *wrong = library->newFunction(MTLSTR("fragment_main"), constants, &error);
    if (wrong) wrong->release();
    if (wrong || !says(error, "is a bool but was given a int")) {
        constants->release();
        return finish("an int value for a bool constant wasn't an error");
    }
    const uint16_t half = 0x3c00;
    constants->reset();
    constants->setConstantValue(&half, MTL::DataTypeHalf, MTLSTR("useVertexColor"));
    error = nullptr;
    MTL::Function *wrongHalf = library->newFunction(MTLSTR("fragment_main"), constants, &error);
    if (wrongHalf) wrongHalf->release();
    if (wrongHalf || !says(error, "is a bool but was given a half (1.0h)")) {
        constants->release();
        return finish("a half value for a bool constant wasn't an error");
    }
    const int16_t shortValue = 1;
    constants->reset();
    constants->setConstantValue(&shortValue, MTL::DataTypeShort, MTLSTR("useVertexColor"));
    error = nullptr;
    MTL::Function *unsupported = library->newFunction(MTLSTR("fragment_main"), constants, &error);
    if (unsupported) unsupported->release();
    constants->release();
    if (unsupported || !says(error, "MTLDataType.short")) return finish("a short value wasn't an error");

    // `brightness` left out: the branch that uses it is taken, so the
    // function can't be made, and the error names it. (The render check
    // gives it by name: its full red is that value, read.)
    error = nullptr;
    MTL::Function *withoutBrightness = makeFragment(library.get(), true, false, &error);
    if (withoutBrightness) withoutBrightness->release();
    if (withoutBrightness || !says(error, "function constant 'brightness' has no value")) {
        std::snprintf(failure, sizeof failure, "a constant left out wasn't an error naming it: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        return finish(failure);
    }
    // Its branch not taken (useVertexColor false), it's not needed.
    error = nullptr;
    MTL::Function *green = makeFragment(library.get(), false, false, &error);
    if (!green) {
        std::snprintf(failure, sizeof failure, "useVertexColor false, brightness unneeded: %s",
                      error ? error->localizedDescription()->utf8String() : "no error");
        return finish(failure);
    }
    green->release();
    return finish(nullptr);
}
