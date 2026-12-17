// Metal for metal-cpp-style C++ off Apple's platforms, over Isomer's Metal
// (metal/cpp/c/IsomerMetalC.h): devices, command queues and buffers, render
// and blit encoders, buffers, textures, samplers, depth-stencil states,
// libraries from Metal Shading Language source, render pipelines, and their
// descriptors. Its backends are Isomer's Metal's: WebGPU on the web, OpenGL
// ES 3.1 on Android and Linux.
//
// Provenance: written for Isomer from the public interface of Apple's
// metal-cpp (its documentation and published API: namespace MTL, class and
// member names, signatures, enum names, ownership rules), with Metal's enum
// values as Isomer's Metal has them (metal/metal/Enums.swift), so that C++
// written against metal-cpp compiles unchanged. No part of metal-cpp's
// headers is copied. On Apple's platforms, use Apple's metal-cpp.
//
// Shaders are Metal Shading Language source (Device::newLibrary(source,…)),
// translated for the backend when the library is made. newLibrary from data
// (a dispatch_data_t), a URL or a path takes MSL source there too, where
// Apple's takes a .metallib; a precompiled .metallib can't be loaded off
// Apple, and is refused with an NS::Error saying so. What isn't here isn't
// implemented: a call to it fails to compile. docs/metal_cpp.md lists what
// is.

#pragma once

#include <functional>

#include "../Foundation/Foundation.hpp"

// dispatch_data_t, for Device::newLibrary(dispatch_data_t, …): libdispatch's
// where its headers are found (as Apple's metal-cpp includes them), Isomer's
// stand-in where they aren't (the web, and most builds for Android and
// Linux). Define ISOMER_DISPATCH_STAND_IN for the stand-in regardless.
#if !defined(ISOMER_DISPATCH_STAND_IN) && (defined(DISPATCH_API_VERSION) || __has_include(<dispatch/dispatch.h>))
#include <dispatch/dispatch.h>
#define ISOMER_MTL_LIBDISPATCH 1
#else
#include "../Isomer/IsomerDispatch.hpp"
#endif

namespace MTL {

// MARK: Enums and options (Metal's raw values)

enum PixelFormat : NS::UInteger {
    PixelFormatInvalid = 0,
    PixelFormatA8Unorm = 1,
    PixelFormatR8Unorm = 10,
    PixelFormatR8Unorm_sRGB = 11,
    PixelFormatR8Snorm = 12,
    PixelFormatR8Uint = 13,
    PixelFormatR8Sint = 14,
    PixelFormatR16Unorm = 20,
    PixelFormatR16Snorm = 22,
    PixelFormatR16Uint = 23,
    PixelFormatR16Sint = 24,
    PixelFormatR16Float = 25,
    PixelFormatRG8Unorm = 30,
    PixelFormatRG8Unorm_sRGB = 31,
    PixelFormatRG8Snorm = 32,
    PixelFormatRG8Uint = 33,
    PixelFormatRG8Sint = 34,
    PixelFormatB5G6R5Unorm = 40,
    PixelFormatA1BGR5Unorm = 41,
    PixelFormatABGR4Unorm = 42,
    PixelFormatBGR5A1Unorm = 43,
    PixelFormatR32Uint = 53,
    PixelFormatR32Sint = 54,
    PixelFormatR32Float = 55,
    PixelFormatRG16Unorm = 60,
    PixelFormatRG16Snorm = 62,
    PixelFormatRG16Uint = 63,
    PixelFormatRG16Sint = 64,
    PixelFormatRG16Float = 65,
    PixelFormatRGBA8Unorm = 70,
    PixelFormatRGBA8Unorm_sRGB = 71,
    PixelFormatRGBA8Snorm = 72,
    PixelFormatRGBA8Uint = 73,
    PixelFormatRGBA8Sint = 74,
    PixelFormatBGRA8Unorm = 80,
    PixelFormatBGRA8Unorm_sRGB = 81,
    PixelFormatRGB10A2Unorm = 90,
    PixelFormatRGB10A2Uint = 91,
    PixelFormatRG11B10Float = 92,
    PixelFormatRGB9E5Float = 93,
    PixelFormatBGR10A2Unorm = 94,
    PixelFormatRG32Uint = 103,
    PixelFormatRG32Sint = 104,
    PixelFormatRG32Float = 105,
    PixelFormatRGBA16Unorm = 110,
    PixelFormatRGBA16Snorm = 112,
    PixelFormatRGBA16Uint = 113,
    PixelFormatRGBA16Sint = 114,
    PixelFormatRGBA16Float = 115,
    PixelFormatRGBA32Uint = 123,
    PixelFormatRGBA32Sint = 124,
    PixelFormatRGBA32Float = 125,
    PixelFormatDepth16Unorm = 250,
    PixelFormatDepth32Float = 252,
    PixelFormatStencil8 = 253,
    PixelFormatDepth24Unorm_Stencil8 = 255,
    PixelFormatDepth32Float_Stencil8 = 260,
    PixelFormatX32_Stencil8 = 261,
    PixelFormatX24_Stencil8 = 262,
};

enum PrimitiveType : NS::UInteger {
    PrimitiveTypePoint = 0,
    PrimitiveTypeLine = 1,
    PrimitiveTypeLineStrip = 2,
    PrimitiveTypeTriangle = 3,
    PrimitiveTypeTriangleStrip = 4,
};

enum PrimitiveTopologyClass : NS::UInteger {
    PrimitiveTopologyClassUnspecified = 0,
    PrimitiveTopologyClassPoint = 1,
    PrimitiveTopologyClassLine = 2,
    PrimitiveTopologyClassTriangle = 3,
};

enum IndexType : NS::UInteger {
    IndexTypeUInt16 = 0,
    IndexTypeUInt32 = 1,
};

enum LoadAction : NS::UInteger {
    LoadActionDontCare = 0,
    LoadActionLoad = 1,
    LoadActionClear = 2,
};

enum StoreAction : NS::UInteger {
    StoreActionDontCare = 0,
    StoreActionStore = 1,
    StoreActionMultisampleResolve = 2,
    StoreActionStoreAndMultisampleResolve = 3,
    StoreActionUnknown = 4,
    StoreActionCustomSampleDepthStore = 5,
};

enum BlendFactor : NS::UInteger {
    BlendFactorZero = 0,
    BlendFactorOne = 1,
    BlendFactorSourceColor = 2,
    BlendFactorOneMinusSourceColor = 3,
    BlendFactorSourceAlpha = 4,
    BlendFactorOneMinusSourceAlpha = 5,
    BlendFactorDestinationColor = 6,
    BlendFactorOneMinusDestinationColor = 7,
    BlendFactorDestinationAlpha = 8,
    BlendFactorOneMinusDestinationAlpha = 9,
    BlendFactorSourceAlphaSaturated = 10,
    BlendFactorBlendColor = 11,
    BlendFactorOneMinusBlendColor = 12,
    BlendFactorBlendAlpha = 13,
    BlendFactorOneMinusBlendAlpha = 14,
    BlendFactorSource1Color = 15,
    BlendFactorOneMinusSource1Color = 16,
    BlendFactorSource1Alpha = 17,
    BlendFactorOneMinusSource1Alpha = 18,
};

enum BlendOperation : NS::UInteger {
    BlendOperationAdd = 0,
    BlendOperationSubtract = 1,
    BlendOperationReverseSubtract = 2,
    BlendOperationMin = 3,
    BlendOperationMax = 4,
};

using ColorWriteMask = NS::UInteger;
enum : ColorWriteMask {
    ColorWriteMaskNone = 0,
    ColorWriteMaskRed = 1 << 3,
    ColorWriteMaskGreen = 1 << 2,
    ColorWriteMaskBlue = 1 << 1,
    ColorWriteMaskAlpha = 1 << 0,
    ColorWriteMaskAll = 0xf,
};

enum CompareFunction : NS::UInteger {
    CompareFunctionNever = 0,
    CompareFunctionLess = 1,
    CompareFunctionEqual = 2,
    CompareFunctionLessEqual = 3,
    CompareFunctionGreater = 4,
    CompareFunctionNotEqual = 5,
    CompareFunctionGreaterEqual = 6,
    CompareFunctionAlways = 7,
};

enum StencilOperation : NS::UInteger {
    StencilOperationKeep = 0,
    StencilOperationZero = 1,
    StencilOperationReplace = 2,
    StencilOperationIncrementClamp = 3,
    StencilOperationDecrementClamp = 4,
    StencilOperationInvert = 5,
    StencilOperationIncrementWrap = 6,
    StencilOperationDecrementWrap = 7,
};

enum SamplerMinMagFilter : NS::UInteger {
    SamplerMinMagFilterNearest = 0,
    SamplerMinMagFilterLinear = 1,
};

enum SamplerMipFilter : NS::UInteger {
    SamplerMipFilterNotMipmapped = 0,
    SamplerMipFilterNearest = 1,
    SamplerMipFilterLinear = 2,
};

enum SamplerAddressMode : NS::UInteger {
    SamplerAddressModeClampToEdge = 0,
    SamplerAddressModeMirrorClampToEdge = 1,
    SamplerAddressModeRepeat = 2,
    SamplerAddressModeMirrorRepeat = 3,
    SamplerAddressModeClampToZero = 4,
    SamplerAddressModeClampToBorderColor = 5,
};

enum SamplerBorderColor : NS::UInteger {
    SamplerBorderColorTransparentBlack = 0,
    SamplerBorderColorOpaqueBlack = 1,
    SamplerBorderColorOpaqueWhite = 2,
};

enum TextureType : NS::UInteger {
    TextureType1D = 0,
    TextureType1DArray = 1,
    TextureType2D = 2,
    TextureType2DArray = 3,
    TextureType2DMultisample = 4,
    TextureTypeCube = 5,
    TextureTypeCubeArray = 6,
    TextureType3D = 7,
    TextureType2DMultisampleArray = 8,
    TextureTypeTextureBuffer = 9,
};

using TextureUsage = NS::UInteger;
enum : TextureUsage {
    TextureUsageUnknown = 0,
    TextureUsageShaderRead = 0x0001,
    TextureUsageShaderWrite = 0x0002,
    TextureUsageRenderTarget = 0x0004,
    TextureUsagePixelFormatView = 0x0010,
    TextureUsageShaderAtomic = 0x0020,
};

enum StorageMode : NS::UInteger {
    StorageModeShared = 0,
    StorageModeManaged = 1,
    StorageModePrivate = 2,
    StorageModeMemoryless = 3,
};

enum CPUCacheMode : NS::UInteger {
    CPUCacheModeDefaultCache = 0,
    CPUCacheModeWriteCombined = 1,
};

enum HazardTrackingMode : NS::UInteger {
    HazardTrackingModeDefault = 0,
    HazardTrackingModeUntracked = 1,
    HazardTrackingModeTracked = 2,
};

using ResourceOptions = NS::UInteger;
enum : ResourceOptions {
    ResourceCPUCacheModeDefaultCache = 0,
    ResourceCPUCacheModeWriteCombined = 1,
    ResourceStorageModeShared = 0,
    ResourceStorageModeManaged = 1 << 4,
    ResourceStorageModePrivate = 2 << 4,
    ResourceStorageModeMemoryless = 3 << 4,
    ResourceHazardTrackingModeDefault = 0,
    ResourceHazardTrackingModeUntracked = 1 << 8,
    ResourceHazardTrackingModeTracked = 2 << 8,
    ResourceOptionCPUCacheModeDefault = 0,
    ResourceOptionCPUCacheModeWriteCombined = 1,
};

enum CullMode : NS::UInteger {
    CullModeNone = 0,
    CullModeFront = 1,
    CullModeBack = 2,
};

enum Winding : NS::UInteger {
    WindingClockwise = 0,
    WindingCounterClockwise = 1,
};

enum TriangleFillMode : NS::UInteger {
    TriangleFillModeFill = 0,
    TriangleFillModeLines = 1,
};

enum DepthClipMode : NS::UInteger {
    DepthClipModeClip = 0,
    DepthClipModeClamp = 1,
};

enum VertexFormat : NS::UInteger {
    VertexFormatInvalid = 0,
    VertexFormatUChar2 = 1,
    VertexFormatUChar3 = 2,
    VertexFormatUChar4 = 3,
    VertexFormatChar2 = 4,
    VertexFormatChar3 = 5,
    VertexFormatChar4 = 6,
    VertexFormatUChar2Normalized = 7,
    VertexFormatUChar3Normalized = 8,
    VertexFormatUChar4Normalized = 9,
    VertexFormatChar2Normalized = 10,
    VertexFormatChar3Normalized = 11,
    VertexFormatChar4Normalized = 12,
    VertexFormatUShort2 = 13,
    VertexFormatUShort3 = 14,
    VertexFormatUShort4 = 15,
    VertexFormatShort2 = 16,
    VertexFormatShort3 = 17,
    VertexFormatShort4 = 18,
    VertexFormatUShort2Normalized = 19,
    VertexFormatUShort3Normalized = 20,
    VertexFormatUShort4Normalized = 21,
    VertexFormatShort2Normalized = 22,
    VertexFormatShort3Normalized = 23,
    VertexFormatShort4Normalized = 24,
    VertexFormatHalf2 = 25,
    VertexFormatHalf3 = 26,
    VertexFormatHalf4 = 27,
    VertexFormatFloat = 28,
    VertexFormatFloat2 = 29,
    VertexFormatFloat3 = 30,
    VertexFormatFloat4 = 31,
    VertexFormatInt = 32,
    VertexFormatInt2 = 33,
    VertexFormatInt3 = 34,
    VertexFormatInt4 = 35,
    VertexFormatUInt = 36,
    VertexFormatUInt2 = 37,
    VertexFormatUInt3 = 38,
    VertexFormatUInt4 = 39,
    VertexFormatInt1010102Normalized = 40,
    VertexFormatUInt1010102Normalized = 41,
    VertexFormatUChar4Normalized_BGRA = 42,
    VertexFormatUChar = 45,
    VertexFormatChar = 46,
    VertexFormatUCharNormalized = 47,
    VertexFormatCharNormalized = 48,
    VertexFormatUShort = 49,
    VertexFormatShort = 50,
    VertexFormatUShortNormalized = 51,
    VertexFormatShortNormalized = 52,
    VertexFormatHalf = 53,
};

enum VertexStepFunction : NS::UInteger {
    VertexStepFunctionConstant = 0,
    VertexStepFunctionPerVertex = 1,
    VertexStepFunctionPerInstance = 2,
};

enum CommandBufferStatus : NS::UInteger {
    CommandBufferStatusNotEnqueued = 0,
    CommandBufferStatusEnqueued = 1,
    CommandBufferStatusCommitted = 2,
    CommandBufferStatusScheduled = 3,
    CommandBufferStatusCompleted = 4,
    CommandBufferStatusError = 5,
};

using CommandBufferErrorOption = NS::UInteger;
enum : CommandBufferErrorOption {
    CommandBufferErrorOptionNone = 0,
    CommandBufferErrorOptionEncoderExecutionStatus = 1 << 0,
};

/// A value's type (FunctionConstantValues). Isomer's Metal takes function
/// constants of bool, int, uint, float and half and their vectors (bool2 to
/// half4); a constant of another type is an error when a function that uses
/// it is made.
enum DataType : NS::UInteger {
    DataTypeNone = 0,
    DataTypeStruct = 1,
    DataTypeArray = 2,
    DataTypeFloat = 3, DataTypeFloat2 = 4, DataTypeFloat3 = 5, DataTypeFloat4 = 6,
    DataTypeFloat2x2 = 7, DataTypeFloat2x3 = 8, DataTypeFloat2x4 = 9,
    DataTypeFloat3x2 = 10, DataTypeFloat3x3 = 11, DataTypeFloat3x4 = 12,
    DataTypeFloat4x2 = 13, DataTypeFloat4x3 = 14, DataTypeFloat4x4 = 15,
    DataTypeHalf = 16, DataTypeHalf2 = 17, DataTypeHalf3 = 18, DataTypeHalf4 = 19,
    DataTypeHalf2x2 = 20, DataTypeHalf2x3 = 21, DataTypeHalf2x4 = 22,
    DataTypeHalf3x2 = 23, DataTypeHalf3x3 = 24, DataTypeHalf3x4 = 25,
    DataTypeHalf4x2 = 26, DataTypeHalf4x3 = 27, DataTypeHalf4x4 = 28,
    DataTypeInt = 29, DataTypeInt2 = 30, DataTypeInt3 = 31, DataTypeInt4 = 32,
    DataTypeUInt = 33, DataTypeUInt2 = 34, DataTypeUInt3 = 35, DataTypeUInt4 = 36,
    DataTypeShort = 37, DataTypeShort2 = 38, DataTypeShort3 = 39, DataTypeShort4 = 40,
    DataTypeUShort = 41, DataTypeUShort2 = 42, DataTypeUShort3 = 43, DataTypeUShort4 = 44,
    DataTypeChar = 45, DataTypeChar2 = 46, DataTypeChar3 = 47, DataTypeChar4 = 48,
    DataTypeUChar = 49, DataTypeUChar2 = 50, DataTypeUChar3 = 51, DataTypeUChar4 = 52,
    DataTypeBool = 53, DataTypeBool2 = 54, DataTypeBool3 = 55, DataTypeBool4 = 56,
    DataTypeTexture = 58,
    DataTypeSampler = 59,
    DataTypePointer = 60,
};

/// What an NS::Error of MTL::LibraryErrorDomain's code says.
enum LibraryError : NS::UInteger {
    LibraryErrorUnsupported = 1,
    LibraryErrorInternal = 2,
    LibraryErrorCompileFailure = 3,
    LibraryErrorCompileWarning = 4,
    LibraryErrorFunctionNotFound = 5,
    LibraryErrorFileNotFound = 6,
};

enum FunctionType : NS::UInteger {
    FunctionTypeVertex = 1,
    FunctionTypeFragment = 2,
    FunctionTypeKernel = 3,
};

enum LanguageVersion : NS::UInteger {
    LanguageVersion1_1 = 65537,
    LanguageVersion1_2 = 65538,
    LanguageVersion2_0 = 131072,
    LanguageVersion2_1 = 131073,
    LanguageVersion2_2 = 131074,
    LanguageVersion2_3 = 131075,
    LanguageVersion2_4 = 131076,
    LanguageVersion3_0 = 196608,
    LanguageVersion3_1 = 196609,
    LanguageVersion3_2 = 196610,
    LanguageVersion4_0 = 262144,
};

enum MathMode : NS::Integer {
    MathModeSafe = 0,
    MathModeRelaxed = 1,
    MathModeFast = 2,
};

enum GPUFamily : NS::Integer {
    GPUFamilyApple1 = 1001,
    GPUFamilyApple2 = 1002,
    GPUFamilyApple3 = 1003,
    GPUFamilyApple4 = 1004,
    GPUFamilyApple5 = 1005,
    GPUFamilyApple6 = 1006,
    GPUFamilyApple7 = 1007,
    GPUFamilyApple8 = 1008,
    GPUFamilyApple9 = 1009,
    GPUFamilyMac2 = 2002,
    GPUFamilyCommon1 = 3001,
    GPUFamilyCommon2 = 3002,
    GPUFamilyCommon3 = 3003,
    GPUFamilyMetal3 = 5001,
};

// MARK: Value types

struct Origin {
    Origin() = default;
    Origin(NS::UInteger x_, NS::UInteger y_, NS::UInteger z_) : x(x_), y(y_), z(z_) {}
    static Origin Make(NS::UInteger x, NS::UInteger y, NS::UInteger z) { return Origin(x, y, z); }
    NS::UInteger x = 0, y = 0, z = 0;
};

struct Size {
    Size() = default;
    Size(NS::UInteger width_, NS::UInteger height_, NS::UInteger depth_) : width(width_), height(height_), depth(depth_) {}
    static Size Make(NS::UInteger width, NS::UInteger height, NS::UInteger depth) { return Size(width, height, depth); }
    NS::UInteger width = 0, height = 0, depth = 0;
};

struct Region {
    Region() = default;
    Region(NS::UInteger x, NS::UInteger width) : origin(x, 0, 0), size(width, 1, 1) {}
    Region(NS::UInteger x, NS::UInteger y, NS::UInteger width, NS::UInteger height)
        : origin(x, y, 0), size(width, height, 1) {}
    Region(NS::UInteger x, NS::UInteger y, NS::UInteger z, NS::UInteger width, NS::UInteger height, NS::UInteger depth)
        : origin(x, y, z), size(width, height, depth) {}
    static Region Make1D(NS::UInteger x, NS::UInteger width) { return Region(x, width); }
    static Region Make2D(NS::UInteger x, NS::UInteger y, NS::UInteger width, NS::UInteger height) {
        return Region(x, y, width, height);
    }
    static Region Make3D(NS::UInteger x, NS::UInteger y, NS::UInteger z, NS::UInteger width, NS::UInteger height,
                         NS::UInteger depth) {
        return Region(x, y, z, width, height, depth);
    }
    Origin origin;
    Size size;
};

struct ClearColor {
    ClearColor() = default;
    ClearColor(double red_, double green_, double blue_, double alpha_)
        : red(red_), green(green_), blue(blue_), alpha(alpha_) {}
    static ClearColor Make(double red, double green, double blue, double alpha) { return ClearColor(red, green, blue, alpha); }
    double red = 0, green = 0, blue = 0, alpha = 1;
};

struct Viewport {
    double originX, originY, width, height, znear, zfar;
};

struct ScissorRect {
    NS::UInteger x, y, width, height;
};

// MARK: The calls beneath

namespace Private {
inline IsoObject h(const void *object) { return NS::Private::handle(object); }
inline int64_t getInt(const void *object, int property) { return isomer_mtl_get_int(h(object), property); }
inline void setInt(const void *object, int property, int64_t value) { isomer_mtl_set_int(h(object), property, value); }
inline double getDouble(const void *object, int property) { return isomer_mtl_get_double(h(object), property); }
inline void setDouble(const void *object, int property, double value) { isomer_mtl_set_double(h(object), property, value); }
template <class T> T *getObject(const void *object, int property) {
    return static_cast<T *>(isomer_mtl_get_object(h(object), property));
}
inline void setObject(const void *object, int property, const void *value) {
    isomer_mtl_set_object(h(object), property, h(value));
}
template <class T> T *make(int kind) { return static_cast<T *>(isomer_mtl_descriptor_new(kind)); }
inline void region6(const Region &region, uint64_t out[6]) {
    out[0] = region.origin.x;
    out[1] = region.origin.y;
    out[2] = region.origin.z;
    out[3] = region.size.width;
    out[4] = region.size.height;
    out[5] = region.size.depth;
}
} // namespace Private

class Device;
class CommandQueue;
class CommandBuffer;
class Buffer;
class Texture;
class Function;
class RenderPassDescriptor;
class RenderCommandEncoder;
class BlitCommandEncoder;

/// What a label and a device are, on the objects that have them.
#define ISOMER_MTL_LABEL_AND_DEVICE                                                                                    \
    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }                         \
    void setLabel(const NS::String *label) { Private::setObject(this, ISO_MTL_LABEL, label); }                       \
    Device *device() const { return Private::getObject<Device>(this, ISO_MTL_DEVICE); }

// MARK: Resources

class Resource : public NS::Referencing<Resource> {
  public:
    ISOMER_MTL_LABEL_AND_DEVICE
    CPUCacheMode cpuCacheMode() const { return CPUCacheMode(Private::getInt(this, ISO_MTL_RESOURCE_CPU_CACHE_MODE)); }
    StorageMode storageMode() const { return StorageMode(Private::getInt(this, ISO_MTL_RESOURCE_STORAGE_MODE)); }
    HazardTrackingMode hazardTrackingMode() const {
        return HazardTrackingMode(Private::getInt(this, ISO_MTL_RESOURCE_HAZARD_TRACKING_MODE));
    }
    ResourceOptions resourceOptions() const { return ResourceOptions(Private::getInt(this, ISO_MTL_RESOURCE_OPTIONS)); }
    NS::UInteger allocatedSize() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RESOURCE_ALLOCATED_SIZE)); }
};

class Buffer : public NS::Referencing<Buffer, Resource> {
  public:
    NS::UInteger length() const { return NS::UInteger(Private::getInt(this, ISO_MTL_BUFFER_LENGTH)); }
    void *contents() { return isomer_mtl_buffer_contents(Private::h(this)); }
    void didModifyRange(NS::Range range) { isomer_mtl_buffer_did_modify_range(Private::h(this), range.location, range.length); }
};

class Texture : public NS::Referencing<Texture, Resource> {
  public:
    TextureType textureType() const { return TextureType(Private::getInt(this, ISO_MTL_TEXTURE_TYPE)); }
    PixelFormat pixelFormat() const { return PixelFormat(Private::getInt(this, ISO_MTL_TEXTURE_PIXEL_FORMAT)); }
    NS::UInteger width() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TEXTURE_WIDTH)); }
    NS::UInteger height() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TEXTURE_HEIGHT)); }
    NS::UInteger depth() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TEXTURE_DEPTH)); }
    NS::UInteger mipmapLevelCount() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TEXTURE_MIPMAP_LEVEL_COUNT)); }
    NS::UInteger sampleCount() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TEXTURE_SAMPLE_COUNT)); }
    NS::UInteger arrayLength() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TEXTURE_ARRAY_LENGTH)); }
    TextureUsage usage() const { return TextureUsage(Private::getInt(this, ISO_MTL_TEXTURE_USAGE)); }
    bool framebufferOnly() const { return Private::getInt(this, ISO_MTL_TEXTURE_FRAMEBUFFER_ONLY) != 0; }
    bool isFramebufferOnly() const { return framebufferOnly(); }

    void replaceRegion(Region region, NS::UInteger level, NS::UInteger slice, const void *pixelBytes,
                       NS::UInteger bytesPerRow, NS::UInteger bytesPerImage) {
        uint64_t values[6];
        Private::region6(region, values);
        isomer_mtl_texture_replace_region(Private::h(this), values, level, slice, pixelBytes, bytesPerRow, bytesPerImage);
    }
    void replaceRegion(Region region, NS::UInteger level, const void *pixelBytes, NS::UInteger bytesPerRow) {
        replaceRegion(region, level, 0, pixelBytes, bytesPerRow, 0);
    }
    void getBytes(void *pixelBytes, NS::UInteger bytesPerRow, NS::UInteger bytesPerImage, Region region,
                  NS::UInteger level, NS::UInteger slice) {
        uint64_t values[6];
        Private::region6(region, values);
        isomer_mtl_texture_get_bytes(Private::h(this), pixelBytes, bytesPerRow, bytesPerImage, values, level, slice);
    }
    void getBytes(void *pixelBytes, NS::UInteger bytesPerRow, Region region, NS::UInteger level) {
        getBytes(pixelBytes, bytesPerRow, 0, region, level, 0);
    }
    /// A view of the texture in `pixelFormat` (+1).
    Texture *newTextureView(PixelFormat pixelFormat) {
        return static_cast<Texture *>(isomer_mtl_texture_new_texture_view(Private::h(this), pixelFormat));
    }
};

// MARK: States, functions and libraries

class SamplerState : public NS::Referencing<SamplerState> {
  public:
    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }
};

class DepthStencilState : public NS::Referencing<DepthStencilState> {
  public:
    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }
};

class RenderPipelineState : public NS::Referencing<RenderPipelineState> {
  public:
    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }
    Device *device() const { return Private::getObject<Device>(this, ISO_MTL_DEVICE); }
    NS::UInteger maxTotalThreadsPerThreadgroup() const {
        return NS::UInteger(Private::getInt(this, ISO_MTL_PIPELINE_MAX_TOTAL_THREADS_PER_THREADGROUP));
    }
};

class Function : public NS::Referencing<Function> {
  public:
    ISOMER_MTL_LABEL_AND_DEVICE
    NS::String *name() const { return Private::getObject<NS::String>(this, ISO_MTL_FUNCTION_NAME); }
    FunctionType functionType() const { return FunctionType(Private::getInt(this, ISO_MTL_FUNCTION_TYPE)); }
};

/// Function constants' values, by index or by name (Library::newFunction).
class FunctionConstantValues : public NS::Copying<FunctionConstantValues> {
  public:
    static FunctionConstantValues *alloc() {
        return Private::make<FunctionConstantValues>(ISO_MTL_FUNCTION_CONSTANT_VALUES);
    }
    FunctionConstantValues *init() { return this; }
    void setConstantValue(const void *value, DataType type, NS::UInteger index) {
        isomer_mtl_function_constant_values_set_index(Private::h(this), value, type, index);
    }
    void setConstantValue(const void *value, DataType type, const NS::String *name) {
        isomer_mtl_function_constant_values_set_name(Private::h(this), value, type, Private::h(name));
    }
    void setConstantValues(const void *values, DataType type, NS::Range range) {
        isomer_mtl_function_constant_values_set_range(Private::h(this), values, type, range.location, range.length);
    }
    void reset() { isomer_mtl_function_constant_values_reset(Private::h(this)); }
};

class Library : public NS::Referencing<Library> {
  public:
    ISOMER_MTL_LABEL_AND_DEVICE
    /// The function named `functionName` (+1), NULL where there is none.
    Function *newFunction(const NS::String *functionName) {
        return static_cast<Function *>(isomer_mtl_library_new_function(Private::h(this), Private::h(functionName)));
    }
    /// The function specialized for its function constants' values (+1), or
    /// NULL with `*error` set.
    Function *newFunction(const NS::String *name, const FunctionConstantValues *constantValues, NS::Error **error) {
        IsoObject failure = nullptr;
        auto *function = static_cast<Function *>(isomer_mtl_library_new_function_with_constants(
            Private::h(this), Private::h(name), Private::h(constantValues), &failure));
        if (error) *error = static_cast<NS::Error *>(failure);
        return function;
    }
};

class CompileOptions : public NS::Referencing<CompileOptions> {
  public:
    static CompileOptions *alloc() { return Private::make<CompileOptions>(ISO_MTL_COMPILE_OPTIONS); }
    CompileOptions *init() { return this; }
    bool fastMathEnabled() const { return Private::getInt(this, ISO_MTL_CO_FAST_MATH_ENABLED) != 0; }
    void setFastMathEnabled(bool enabled) { Private::setInt(this, ISO_MTL_CO_FAST_MATH_ENABLED, enabled); }
    LanguageVersion languageVersion() const { return LanguageVersion(Private::getInt(this, ISO_MTL_CO_LANGUAGE_VERSION)); }
    void setLanguageVersion(LanguageVersion version) { Private::setInt(this, ISO_MTL_CO_LANGUAGE_VERSION, version); }
    MathMode mathMode() const { return MathMode(Private::getInt(this, ISO_MTL_CO_MATH_MODE)); }
    void setMathMode(MathMode mode) { Private::setInt(this, ISO_MTL_CO_MATH_MODE, mode); }
    bool preserveInvariance() const { return Private::getInt(this, ISO_MTL_CO_PRESERVE_INVARIANCE) != 0; }
    void setPreserveInvariance(bool preserve) { Private::setInt(this, ISO_MTL_CO_PRESERVE_INVARIANCE, preserve); }
};

// MARK: Descriptors

class TextureDescriptor : public NS::Copying<TextureDescriptor> {
  public:
    static TextureDescriptor *alloc() { return Private::make<TextureDescriptor>(ISO_MTL_TEXTURE_DESCRIPTOR); }
    TextureDescriptor *init() { return this; }
    /// A 2D texture's descriptor (autoreleased).
    static TextureDescriptor *texture2DDescriptor(PixelFormat pixelFormat, NS::UInteger width, NS::UInteger height,
                                                  bool mipmapped) {
        return static_cast<TextureDescriptor *>(
            isomer_ns_autorelease(isomer_mtl_texture_descriptor_2d(pixelFormat, width, height, mipmapped)));
    }

    TextureType textureType() const { return TextureType(Private::getInt(this, ISO_MTL_TD_TEXTURE_TYPE)); }
    void setTextureType(TextureType type) { Private::setInt(this, ISO_MTL_TD_TEXTURE_TYPE, type); }
    PixelFormat pixelFormat() const { return PixelFormat(Private::getInt(this, ISO_MTL_TD_PIXEL_FORMAT)); }
    void setPixelFormat(PixelFormat format) { Private::setInt(this, ISO_MTL_TD_PIXEL_FORMAT, format); }
    NS::UInteger width() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TD_WIDTH)); }
    void setWidth(NS::UInteger width) { Private::setInt(this, ISO_MTL_TD_WIDTH, int64_t(width)); }
    NS::UInteger height() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TD_HEIGHT)); }
    void setHeight(NS::UInteger height) { Private::setInt(this, ISO_MTL_TD_HEIGHT, int64_t(height)); }
    NS::UInteger depth() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TD_DEPTH)); }
    void setDepth(NS::UInteger depth) { Private::setInt(this, ISO_MTL_TD_DEPTH, int64_t(depth)); }
    NS::UInteger mipmapLevelCount() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TD_MIPMAP_LEVEL_COUNT)); }
    void setMipmapLevelCount(NS::UInteger count) { Private::setInt(this, ISO_MTL_TD_MIPMAP_LEVEL_COUNT, int64_t(count)); }
    NS::UInteger sampleCount() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TD_SAMPLE_COUNT)); }
    void setSampleCount(NS::UInteger count) { Private::setInt(this, ISO_MTL_TD_SAMPLE_COUNT, int64_t(count)); }
    NS::UInteger arrayLength() const { return NS::UInteger(Private::getInt(this, ISO_MTL_TD_ARRAY_LENGTH)); }
    void setArrayLength(NS::UInteger length) { Private::setInt(this, ISO_MTL_TD_ARRAY_LENGTH, int64_t(length)); }
    ResourceOptions resourceOptions() const { return ResourceOptions(Private::getInt(this, ISO_MTL_TD_RESOURCE_OPTIONS)); }
    void setResourceOptions(ResourceOptions options) { Private::setInt(this, ISO_MTL_TD_RESOURCE_OPTIONS, int64_t(options)); }
    CPUCacheMode cpuCacheMode() const { return CPUCacheMode(Private::getInt(this, ISO_MTL_TD_CPU_CACHE_MODE)); }
    void setCpuCacheMode(CPUCacheMode mode) { Private::setInt(this, ISO_MTL_TD_CPU_CACHE_MODE, mode); }
    StorageMode storageMode() const { return StorageMode(Private::getInt(this, ISO_MTL_TD_STORAGE_MODE)); }
    void setStorageMode(StorageMode mode) { Private::setInt(this, ISO_MTL_TD_STORAGE_MODE, mode); }
    HazardTrackingMode hazardTrackingMode() const {
        return HazardTrackingMode(Private::getInt(this, ISO_MTL_TD_HAZARD_TRACKING_MODE));
    }
    void setHazardTrackingMode(HazardTrackingMode mode) { Private::setInt(this, ISO_MTL_TD_HAZARD_TRACKING_MODE, mode); }
    TextureUsage usage() const { return TextureUsage(Private::getInt(this, ISO_MTL_TD_USAGE)); }
    void setUsage(TextureUsage usage) { Private::setInt(this, ISO_MTL_TD_USAGE, int64_t(usage)); }
    bool allowGPUOptimizedContents() const { return Private::getInt(this, ISO_MTL_TD_ALLOW_GPU_OPTIMIZED_CONTENTS) != 0; }
    void setAllowGPUOptimizedContents(bool allow) { Private::setInt(this, ISO_MTL_TD_ALLOW_GPU_OPTIMIZED_CONTENTS, allow); }
};

class SamplerDescriptor : public NS::Referencing<SamplerDescriptor> {
  public:
    static SamplerDescriptor *alloc() { return Private::make<SamplerDescriptor>(ISO_MTL_SAMPLER_DESCRIPTOR); }
    SamplerDescriptor *init() { return this; }

    SamplerMinMagFilter minFilter() const { return SamplerMinMagFilter(Private::getInt(this, ISO_MTL_SD_MIN_FILTER)); }
    void setMinFilter(SamplerMinMagFilter filter) { Private::setInt(this, ISO_MTL_SD_MIN_FILTER, filter); }
    SamplerMinMagFilter magFilter() const { return SamplerMinMagFilter(Private::getInt(this, ISO_MTL_SD_MAG_FILTER)); }
    void setMagFilter(SamplerMinMagFilter filter) { Private::setInt(this, ISO_MTL_SD_MAG_FILTER, filter); }
    SamplerMipFilter mipFilter() const { return SamplerMipFilter(Private::getInt(this, ISO_MTL_SD_MIP_FILTER)); }
    void setMipFilter(SamplerMipFilter filter) { Private::setInt(this, ISO_MTL_SD_MIP_FILTER, filter); }
    NS::UInteger maxAnisotropy() const { return NS::UInteger(Private::getInt(this, ISO_MTL_SD_MAX_ANISOTROPY)); }
    void setMaxAnisotropy(NS::UInteger anisotropy) { Private::setInt(this, ISO_MTL_SD_MAX_ANISOTROPY, int64_t(anisotropy)); }
    SamplerAddressMode sAddressMode() const { return SamplerAddressMode(Private::getInt(this, ISO_MTL_SD_S_ADDRESS_MODE)); }
    void setSAddressMode(SamplerAddressMode mode) { Private::setInt(this, ISO_MTL_SD_S_ADDRESS_MODE, mode); }
    SamplerAddressMode tAddressMode() const { return SamplerAddressMode(Private::getInt(this, ISO_MTL_SD_T_ADDRESS_MODE)); }
    void setTAddressMode(SamplerAddressMode mode) { Private::setInt(this, ISO_MTL_SD_T_ADDRESS_MODE, mode); }
    SamplerAddressMode rAddressMode() const { return SamplerAddressMode(Private::getInt(this, ISO_MTL_SD_R_ADDRESS_MODE)); }
    void setRAddressMode(SamplerAddressMode mode) { Private::setInt(this, ISO_MTL_SD_R_ADDRESS_MODE, mode); }
    SamplerBorderColor borderColor() const { return SamplerBorderColor(Private::getInt(this, ISO_MTL_SD_BORDER_COLOR)); }
    void setBorderColor(SamplerBorderColor color) { Private::setInt(this, ISO_MTL_SD_BORDER_COLOR, color); }
    bool normalizedCoordinates() const { return Private::getInt(this, ISO_MTL_SD_NORMALIZED_COORDINATES) != 0; }
    void setNormalizedCoordinates(bool normalized) { Private::setInt(this, ISO_MTL_SD_NORMALIZED_COORDINATES, normalized); }
    float lodMinClamp() const { return float(Private::getDouble(this, ISO_MTL_SD_LOD_MIN_CLAMP)); }
    void setLodMinClamp(float clamp) { Private::setDouble(this, ISO_MTL_SD_LOD_MIN_CLAMP, clamp); }
    float lodMaxClamp() const { return float(Private::getDouble(this, ISO_MTL_SD_LOD_MAX_CLAMP)); }
    void setLodMaxClamp(float clamp) { Private::setDouble(this, ISO_MTL_SD_LOD_MAX_CLAMP, clamp); }
    bool lodAverage() const { return Private::getInt(this, ISO_MTL_SD_LOD_AVERAGE) != 0; }
    void setLodAverage(bool average) { Private::setInt(this, ISO_MTL_SD_LOD_AVERAGE, average); }
    CompareFunction compareFunction() const { return CompareFunction(Private::getInt(this, ISO_MTL_SD_COMPARE_FUNCTION)); }
    void setCompareFunction(CompareFunction function) { Private::setInt(this, ISO_MTL_SD_COMPARE_FUNCTION, function); }
    bool supportArgumentBuffers() const { return Private::getInt(this, ISO_MTL_SD_SUPPORT_ARGUMENT_BUFFERS) != 0; }
    void setSupportArgumentBuffers(bool support) { Private::setInt(this, ISO_MTL_SD_SUPPORT_ARGUMENT_BUFFERS, support); }
    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }
    void setLabel(const NS::String *label) { Private::setObject(this, ISO_MTL_LABEL, label); }
};

class StencilDescriptor : public NS::Copying<StencilDescriptor> {
  public:
    static StencilDescriptor *alloc() { return Private::make<StencilDescriptor>(ISO_MTL_STENCIL_DESCRIPTOR); }
    StencilDescriptor *init() { return this; }

    CompareFunction stencilCompareFunction() const {
        return CompareFunction(Private::getInt(this, ISO_MTL_STD_COMPARE_FUNCTION));
    }
    void setStencilCompareFunction(CompareFunction function) { Private::setInt(this, ISO_MTL_STD_COMPARE_FUNCTION, function); }
    StencilOperation stencilFailureOperation() const {
        return StencilOperation(Private::getInt(this, ISO_MTL_STD_STENCIL_FAILURE_OPERATION));
    }
    void setStencilFailureOperation(StencilOperation operation) {
        Private::setInt(this, ISO_MTL_STD_STENCIL_FAILURE_OPERATION, operation);
    }
    StencilOperation depthFailureOperation() const {
        return StencilOperation(Private::getInt(this, ISO_MTL_STD_DEPTH_FAILURE_OPERATION));
    }
    void setDepthFailureOperation(StencilOperation operation) {
        Private::setInt(this, ISO_MTL_STD_DEPTH_FAILURE_OPERATION, operation);
    }
    StencilOperation depthStencilPassOperation() const {
        return StencilOperation(Private::getInt(this, ISO_MTL_STD_DEPTH_STENCIL_PASS_OPERATION));
    }
    void setDepthStencilPassOperation(StencilOperation operation) {
        Private::setInt(this, ISO_MTL_STD_DEPTH_STENCIL_PASS_OPERATION, operation);
    }
    uint32_t readMask() const { return uint32_t(Private::getInt(this, ISO_MTL_STD_READ_MASK)); }
    void setReadMask(uint32_t mask) { Private::setInt(this, ISO_MTL_STD_READ_MASK, mask); }
    uint32_t writeMask() const { return uint32_t(Private::getInt(this, ISO_MTL_STD_WRITE_MASK)); }
    void setWriteMask(uint32_t mask) { Private::setInt(this, ISO_MTL_STD_WRITE_MASK, mask); }
};

class DepthStencilDescriptor : public NS::Referencing<DepthStencilDescriptor> {
  public:
    static DepthStencilDescriptor *alloc() { return Private::make<DepthStencilDescriptor>(ISO_MTL_DEPTH_STENCIL_DESCRIPTOR); }
    DepthStencilDescriptor *init() { return this; }

    CompareFunction depthCompareFunction() const {
        return CompareFunction(Private::getInt(this, ISO_MTL_DSD_DEPTH_COMPARE_FUNCTION));
    }
    void setDepthCompareFunction(CompareFunction function) {
        Private::setInt(this, ISO_MTL_DSD_DEPTH_COMPARE_FUNCTION, function);
    }
    bool depthWriteEnabled() const { return Private::getInt(this, ISO_MTL_DSD_DEPTH_WRITE_ENABLED) != 0; }
    bool isDepthWriteEnabled() const { return depthWriteEnabled(); }
    void setDepthWriteEnabled(bool enabled) { Private::setInt(this, ISO_MTL_DSD_DEPTH_WRITE_ENABLED, enabled); }
    StencilDescriptor *frontFaceStencil() const {
        return Private::getObject<StencilDescriptor>(this, ISO_MTL_DSD_FRONT_FACE_STENCIL);
    }
    void setFrontFaceStencil(const StencilDescriptor *stencil) {
        Private::setObject(this, ISO_MTL_DSD_FRONT_FACE_STENCIL, stencil);
    }
    StencilDescriptor *backFaceStencil() const {
        return Private::getObject<StencilDescriptor>(this, ISO_MTL_DSD_BACK_FACE_STENCIL);
    }
    void setBackFaceStencil(const StencilDescriptor *stencil) { Private::setObject(this, ISO_MTL_DSD_BACK_FACE_STENCIL, stencil); }
    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }
    void setLabel(const NS::String *label) { Private::setObject(this, ISO_MTL_LABEL, label); }
};

/// A descriptor array's element, made the first time it's asked for (+0).
template <class _Element> class _IsomerArray : public NS::Referencing<_IsomerArray<_Element>> {
  public:
    _Element *object(NS::UInteger index) const {
        return static_cast<_Element *>(isomer_mtl_array_object(Private::h(this), index));
    }
    void setObject(const _Element *element, NS::UInteger index) {
        isomer_mtl_array_set_object(Private::h(this), Private::h(element), index);
    }
};

class VertexAttributeDescriptor : public NS::Referencing<VertexAttributeDescriptor> {
  public:
    static VertexAttributeDescriptor *alloc() {
        return Private::make<VertexAttributeDescriptor>(ISO_MTL_VERTEX_ATTRIBUTE_DESCRIPTOR);
    }
    VertexAttributeDescriptor *init() { return this; }
    VertexFormat format() const { return VertexFormat(Private::getInt(this, ISO_MTL_VAD_FORMAT)); }
    void setFormat(VertexFormat format) { Private::setInt(this, ISO_MTL_VAD_FORMAT, format); }
    NS::UInteger offset() const { return NS::UInteger(Private::getInt(this, ISO_MTL_VAD_OFFSET)); }
    void setOffset(NS::UInteger offset) { Private::setInt(this, ISO_MTL_VAD_OFFSET, int64_t(offset)); }
    NS::UInteger bufferIndex() const { return NS::UInteger(Private::getInt(this, ISO_MTL_VAD_BUFFER_INDEX)); }
    void setBufferIndex(NS::UInteger index) { Private::setInt(this, ISO_MTL_VAD_BUFFER_INDEX, int64_t(index)); }
};

class VertexBufferLayoutDescriptor : public NS::Referencing<VertexBufferLayoutDescriptor> {
  public:
    static VertexBufferLayoutDescriptor *alloc() {
        return Private::make<VertexBufferLayoutDescriptor>(ISO_MTL_VERTEX_BUFFER_LAYOUT_DESCRIPTOR);
    }
    VertexBufferLayoutDescriptor *init() { return this; }
    NS::UInteger stride() const { return NS::UInteger(Private::getInt(this, ISO_MTL_VBLD_STRIDE)); }
    void setStride(NS::UInteger stride) { Private::setInt(this, ISO_MTL_VBLD_STRIDE, int64_t(stride)); }
    VertexStepFunction stepFunction() const { return VertexStepFunction(Private::getInt(this, ISO_MTL_VBLD_STEP_FUNCTION)); }
    void setStepFunction(VertexStepFunction function) { Private::setInt(this, ISO_MTL_VBLD_STEP_FUNCTION, function); }
    NS::UInteger stepRate() const { return NS::UInteger(Private::getInt(this, ISO_MTL_VBLD_STEP_RATE)); }
    void setStepRate(NS::UInteger rate) { Private::setInt(this, ISO_MTL_VBLD_STEP_RATE, int64_t(rate)); }
};

using VertexAttributeDescriptorArray = _IsomerArray<VertexAttributeDescriptor>;
using VertexBufferLayoutDescriptorArray = _IsomerArray<VertexBufferLayoutDescriptor>;

class VertexDescriptor : public NS::Referencing<VertexDescriptor> {
  public:
    static VertexDescriptor *alloc() { return Private::make<VertexDescriptor>(ISO_MTL_VERTEX_DESCRIPTOR); }
    VertexDescriptor *init() { return this; }
    /// An empty vertex descriptor (autoreleased).
    static VertexDescriptor *vertexDescriptor() {
        return static_cast<VertexDescriptor *>(isomer_ns_autorelease(isomer_mtl_descriptor_new(ISO_MTL_VERTEX_DESCRIPTOR)));
    }
    VertexAttributeDescriptorArray *attributes() const {
        return Private::getObject<VertexAttributeDescriptorArray>(this, ISO_MTL_VD_ATTRIBUTES);
    }
    VertexBufferLayoutDescriptorArray *layouts() const {
        return Private::getObject<VertexBufferLayoutDescriptorArray>(this, ISO_MTL_VD_LAYOUTS);
    }
};

class RenderPipelineColorAttachmentDescriptor : public NS::Referencing<RenderPipelineColorAttachmentDescriptor> {
  public:
    static RenderPipelineColorAttachmentDescriptor *alloc() {
        return Private::make<RenderPipelineColorAttachmentDescriptor>(ISO_MTL_RENDER_PIPELINE_COLOR_ATTACHMENT_DESCRIPTOR);
    }
    RenderPipelineColorAttachmentDescriptor *init() { return this; }
    PixelFormat pixelFormat() const { return PixelFormat(Private::getInt(this, ISO_MTL_RPCAD_PIXEL_FORMAT)); }
    void setPixelFormat(PixelFormat format) { Private::setInt(this, ISO_MTL_RPCAD_PIXEL_FORMAT, format); }
    bool blendingEnabled() const { return Private::getInt(this, ISO_MTL_RPCAD_BLENDING_ENABLED) != 0; }
    bool isBlendingEnabled() const { return blendingEnabled(); }
    void setBlendingEnabled(bool enabled) { Private::setInt(this, ISO_MTL_RPCAD_BLENDING_ENABLED, enabled); }
    BlendFactor sourceRGBBlendFactor() const { return BlendFactor(Private::getInt(this, ISO_MTL_RPCAD_SOURCE_RGB_BLEND_FACTOR)); }
    void setSourceRGBBlendFactor(BlendFactor factor) { Private::setInt(this, ISO_MTL_RPCAD_SOURCE_RGB_BLEND_FACTOR, factor); }
    BlendFactor destinationRGBBlendFactor() const {
        return BlendFactor(Private::getInt(this, ISO_MTL_RPCAD_DESTINATION_RGB_BLEND_FACTOR));
    }
    void setDestinationRGBBlendFactor(BlendFactor factor) {
        Private::setInt(this, ISO_MTL_RPCAD_DESTINATION_RGB_BLEND_FACTOR, factor);
    }
    BlendOperation rgbBlendOperation() const { return BlendOperation(Private::getInt(this, ISO_MTL_RPCAD_RGB_BLEND_OPERATION)); }
    void setRgbBlendOperation(BlendOperation operation) { Private::setInt(this, ISO_MTL_RPCAD_RGB_BLEND_OPERATION, operation); }
    BlendFactor sourceAlphaBlendFactor() const {
        return BlendFactor(Private::getInt(this, ISO_MTL_RPCAD_SOURCE_ALPHA_BLEND_FACTOR));
    }
    void setSourceAlphaBlendFactor(BlendFactor factor) { Private::setInt(this, ISO_MTL_RPCAD_SOURCE_ALPHA_BLEND_FACTOR, factor); }
    BlendFactor destinationAlphaBlendFactor() const {
        return BlendFactor(Private::getInt(this, ISO_MTL_RPCAD_DESTINATION_ALPHA_BLEND_FACTOR));
    }
    void setDestinationAlphaBlendFactor(BlendFactor factor) {
        Private::setInt(this, ISO_MTL_RPCAD_DESTINATION_ALPHA_BLEND_FACTOR, factor);
    }
    BlendOperation alphaBlendOperation() const {
        return BlendOperation(Private::getInt(this, ISO_MTL_RPCAD_ALPHA_BLEND_OPERATION));
    }
    void setAlphaBlendOperation(BlendOperation operation) {
        Private::setInt(this, ISO_MTL_RPCAD_ALPHA_BLEND_OPERATION, operation);
    }
    ColorWriteMask writeMask() const { return ColorWriteMask(Private::getInt(this, ISO_MTL_RPCAD_WRITE_MASK)); }
    void setWriteMask(ColorWriteMask mask) { Private::setInt(this, ISO_MTL_RPCAD_WRITE_MASK, int64_t(mask)); }
};

using RenderPipelineColorAttachmentDescriptorArray = _IsomerArray<RenderPipelineColorAttachmentDescriptor>;

class RenderPipelineDescriptor : public NS::Referencing<RenderPipelineDescriptor> {
  public:
    static RenderPipelineDescriptor *alloc() {
        return Private::make<RenderPipelineDescriptor>(ISO_MTL_RENDER_PIPELINE_DESCRIPTOR);
    }
    RenderPipelineDescriptor *init() { return this; }

    NS::String *label() const { return Private::getObject<NS::String>(this, ISO_MTL_LABEL); }
    void setLabel(const NS::String *label) { Private::setObject(this, ISO_MTL_LABEL, label); }
    Function *vertexFunction() const { return Private::getObject<Function>(this, ISO_MTL_RPD_VERTEX_FUNCTION); }
    void setVertexFunction(const Function *function) { Private::setObject(this, ISO_MTL_RPD_VERTEX_FUNCTION, function); }
    Function *fragmentFunction() const { return Private::getObject<Function>(this, ISO_MTL_RPD_FRAGMENT_FUNCTION); }
    void setFragmentFunction(const Function *function) { Private::setObject(this, ISO_MTL_RPD_FRAGMENT_FUNCTION, function); }
    VertexDescriptor *vertexDescriptor() const {
        return Private::getObject<VertexDescriptor>(this, ISO_MTL_RPD_VERTEX_DESCRIPTOR);
    }
    void setVertexDescriptor(const VertexDescriptor *descriptor) {
        Private::setObject(this, ISO_MTL_RPD_VERTEX_DESCRIPTOR, descriptor);
    }
    RenderPipelineColorAttachmentDescriptorArray *colorAttachments() const {
        return Private::getObject<RenderPipelineColorAttachmentDescriptorArray>(this, ISO_MTL_RPD_COLOR_ATTACHMENTS);
    }
    PixelFormat depthAttachmentPixelFormat() const {
        return PixelFormat(Private::getInt(this, ISO_MTL_RPD_DEPTH_ATTACHMENT_PIXEL_FORMAT));
    }
    void setDepthAttachmentPixelFormat(PixelFormat format) {
        Private::setInt(this, ISO_MTL_RPD_DEPTH_ATTACHMENT_PIXEL_FORMAT, format);
    }
    PixelFormat stencilAttachmentPixelFormat() const {
        return PixelFormat(Private::getInt(this, ISO_MTL_RPD_STENCIL_ATTACHMENT_PIXEL_FORMAT));
    }
    void setStencilAttachmentPixelFormat(PixelFormat format) {
        Private::setInt(this, ISO_MTL_RPD_STENCIL_ATTACHMENT_PIXEL_FORMAT, format);
    }
    NS::UInteger rasterSampleCount() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPD_RASTER_SAMPLE_COUNT)); }
    void setRasterSampleCount(NS::UInteger count) { Private::setInt(this, ISO_MTL_RPD_RASTER_SAMPLE_COUNT, int64_t(count)); }
    NS::UInteger sampleCount() const { return rasterSampleCount(); }
    void setSampleCount(NS::UInteger count) { setRasterSampleCount(count); }
    bool alphaToCoverageEnabled() const { return Private::getInt(this, ISO_MTL_RPD_ALPHA_TO_COVERAGE_ENABLED) != 0; }
    bool isAlphaToCoverageEnabled() const { return alphaToCoverageEnabled(); }
    void setAlphaToCoverageEnabled(bool enabled) { Private::setInt(this, ISO_MTL_RPD_ALPHA_TO_COVERAGE_ENABLED, enabled); }
    bool alphaToOneEnabled() const { return Private::getInt(this, ISO_MTL_RPD_ALPHA_TO_ONE_ENABLED) != 0; }
    bool isAlphaToOneEnabled() const { return alphaToOneEnabled(); }
    void setAlphaToOneEnabled(bool enabled) { Private::setInt(this, ISO_MTL_RPD_ALPHA_TO_ONE_ENABLED, enabled); }
    bool rasterizationEnabled() const { return Private::getInt(this, ISO_MTL_RPD_RASTERIZATION_ENABLED) != 0; }
    bool isRasterizationEnabled() const { return rasterizationEnabled(); }
    void setRasterizationEnabled(bool enabled) { Private::setInt(this, ISO_MTL_RPD_RASTERIZATION_ENABLED, enabled); }
    PrimitiveTopologyClass inputPrimitiveTopology() const {
        return PrimitiveTopologyClass(Private::getInt(this, ISO_MTL_RPD_INPUT_PRIMITIVE_TOPOLOGY));
    }
    void setInputPrimitiveTopology(PrimitiveTopologyClass topology) {
        Private::setInt(this, ISO_MTL_RPD_INPUT_PRIMITIVE_TOPOLOGY, topology);
    }
};

// (Only the texture and stencil descriptors can be copied yet: copy() on the
// others is missing, so it fails to compile.)
class RenderPassAttachmentDescriptor : public NS::Referencing<RenderPassAttachmentDescriptor> {
  public:
    Texture *texture() const { return Private::getObject<Texture>(this, ISO_MTL_RPA_TEXTURE); }
    void setTexture(const Texture *texture) { Private::setObject(this, ISO_MTL_RPA_TEXTURE, texture); }
    NS::UInteger level() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPA_LEVEL)); }
    void setLevel(NS::UInteger level) { Private::setInt(this, ISO_MTL_RPA_LEVEL, int64_t(level)); }
    NS::UInteger slice() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPA_SLICE)); }
    void setSlice(NS::UInteger slice) { Private::setInt(this, ISO_MTL_RPA_SLICE, int64_t(slice)); }
    NS::UInteger depthPlane() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPA_DEPTH_PLANE)); }
    void setDepthPlane(NS::UInteger plane) { Private::setInt(this, ISO_MTL_RPA_DEPTH_PLANE, int64_t(plane)); }
    Texture *resolveTexture() const { return Private::getObject<Texture>(this, ISO_MTL_RPA_RESOLVE_TEXTURE); }
    void setResolveTexture(const Texture *texture) { Private::setObject(this, ISO_MTL_RPA_RESOLVE_TEXTURE, texture); }
    NS::UInteger resolveLevel() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPA_RESOLVE_LEVEL)); }
    void setResolveLevel(NS::UInteger level) { Private::setInt(this, ISO_MTL_RPA_RESOLVE_LEVEL, int64_t(level)); }
    NS::UInteger resolveSlice() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPA_RESOLVE_SLICE)); }
    void setResolveSlice(NS::UInteger slice) { Private::setInt(this, ISO_MTL_RPA_RESOLVE_SLICE, int64_t(slice)); }
    NS::UInteger resolveDepthPlane() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPA_RESOLVE_DEPTH_PLANE)); }
    void setResolveDepthPlane(NS::UInteger plane) { Private::setInt(this, ISO_MTL_RPA_RESOLVE_DEPTH_PLANE, int64_t(plane)); }
    LoadAction loadAction() const { return LoadAction(Private::getInt(this, ISO_MTL_RPA_LOAD_ACTION)); }
    void setLoadAction(LoadAction action) { Private::setInt(this, ISO_MTL_RPA_LOAD_ACTION, action); }
    StoreAction storeAction() const { return StoreAction(Private::getInt(this, ISO_MTL_RPA_STORE_ACTION)); }
    void setStoreAction(StoreAction action) { Private::setInt(this, ISO_MTL_RPA_STORE_ACTION, action); }
};

class RenderPassColorAttachmentDescriptor
    : public NS::Referencing<RenderPassColorAttachmentDescriptor, RenderPassAttachmentDescriptor> {
  public:
    static RenderPassColorAttachmentDescriptor *alloc() {
        return Private::make<RenderPassColorAttachmentDescriptor>(ISO_MTL_RENDER_PASS_COLOR_ATTACHMENT_DESCRIPTOR);
    }
    RenderPassColorAttachmentDescriptor *init() { return this; }
    ClearColor clearColor() const {
        return ClearColor(Private::getDouble(this, ISO_MTL_RPA_CLEAR_RED), Private::getDouble(this, ISO_MTL_RPA_CLEAR_GREEN),
                          Private::getDouble(this, ISO_MTL_RPA_CLEAR_BLUE), Private::getDouble(this, ISO_MTL_RPA_CLEAR_ALPHA));
    }
    void setClearColor(ClearColor color) {
        Private::setDouble(this, ISO_MTL_RPA_CLEAR_RED, color.red);
        Private::setDouble(this, ISO_MTL_RPA_CLEAR_GREEN, color.green);
        Private::setDouble(this, ISO_MTL_RPA_CLEAR_BLUE, color.blue);
        Private::setDouble(this, ISO_MTL_RPA_CLEAR_ALPHA, color.alpha);
    }
};

class RenderPassDepthAttachmentDescriptor
    : public NS::Referencing<RenderPassDepthAttachmentDescriptor, RenderPassAttachmentDescriptor> {
  public:
    static RenderPassDepthAttachmentDescriptor *alloc() {
        return Private::make<RenderPassDepthAttachmentDescriptor>(ISO_MTL_RENDER_PASS_DEPTH_ATTACHMENT_DESCRIPTOR);
    }
    RenderPassDepthAttachmentDescriptor *init() { return this; }
    double clearDepth() const { return Private::getDouble(this, ISO_MTL_RPA_CLEAR_DEPTH); }
    void setClearDepth(double depth) { Private::setDouble(this, ISO_MTL_RPA_CLEAR_DEPTH, depth); }
};

class RenderPassStencilAttachmentDescriptor
    : public NS::Referencing<RenderPassStencilAttachmentDescriptor, RenderPassAttachmentDescriptor> {
  public:
    static RenderPassStencilAttachmentDescriptor *alloc() {
        return Private::make<RenderPassStencilAttachmentDescriptor>(ISO_MTL_RENDER_PASS_STENCIL_ATTACHMENT_DESCRIPTOR);
    }
    RenderPassStencilAttachmentDescriptor *init() { return this; }
    uint32_t clearStencil() const { return uint32_t(Private::getInt(this, ISO_MTL_RPA_CLEAR_STENCIL)); }
    void setClearStencil(uint32_t stencil) { Private::setInt(this, ISO_MTL_RPA_CLEAR_STENCIL, stencil); }
};

using RenderPassColorAttachmentDescriptorArray = _IsomerArray<RenderPassColorAttachmentDescriptor>;

class RenderPassDescriptor : public NS::Referencing<RenderPassDescriptor> {
  public:
    static RenderPassDescriptor *alloc() { return Private::make<RenderPassDescriptor>(ISO_MTL_RENDER_PASS_DESCRIPTOR); }
    RenderPassDescriptor *init() { return this; }
    /// A render pass descriptor (autoreleased).
    static RenderPassDescriptor *renderPassDescriptor() {
        return static_cast<RenderPassDescriptor *>(isomer_ns_autorelease(isomer_mtl_descriptor_new(ISO_MTL_RENDER_PASS_DESCRIPTOR)));
    }

    RenderPassColorAttachmentDescriptorArray *colorAttachments() const {
        return Private::getObject<RenderPassColorAttachmentDescriptorArray>(this, ISO_MTL_RPASS_COLOR_ATTACHMENTS);
    }
    RenderPassDepthAttachmentDescriptor *depthAttachment() const {
        return Private::getObject<RenderPassDepthAttachmentDescriptor>(this, ISO_MTL_RPASS_DEPTH_ATTACHMENT);
    }
    void setDepthAttachment(const RenderPassDepthAttachmentDescriptor *attachment) {
        Private::setObject(this, ISO_MTL_RPASS_DEPTH_ATTACHMENT, attachment);
    }
    RenderPassStencilAttachmentDescriptor *stencilAttachment() const {
        return Private::getObject<RenderPassStencilAttachmentDescriptor>(this, ISO_MTL_RPASS_STENCIL_ATTACHMENT);
    }
    void setStencilAttachment(const RenderPassStencilAttachmentDescriptor *attachment) {
        Private::setObject(this, ISO_MTL_RPASS_STENCIL_ATTACHMENT, attachment);
    }
    Buffer *visibilityResultBuffer() const { return Private::getObject<Buffer>(this, ISO_MTL_RPASS_VISIBILITY_RESULT_BUFFER); }
    void setVisibilityResultBuffer(const Buffer *buffer) { Private::setObject(this, ISO_MTL_RPASS_VISIBILITY_RESULT_BUFFER, buffer); }
    NS::UInteger renderTargetWidth() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPASS_RENDER_TARGET_WIDTH)); }
    void setRenderTargetWidth(NS::UInteger width) { Private::setInt(this, ISO_MTL_RPASS_RENDER_TARGET_WIDTH, int64_t(width)); }
    NS::UInteger renderTargetHeight() const { return NS::UInteger(Private::getInt(this, ISO_MTL_RPASS_RENDER_TARGET_HEIGHT)); }
    void setRenderTargetHeight(NS::UInteger height) { Private::setInt(this, ISO_MTL_RPASS_RENDER_TARGET_HEIGHT, int64_t(height)); }
    NS::UInteger renderTargetArrayLength() const {
        return NS::UInteger(Private::getInt(this, ISO_MTL_RPASS_RENDER_TARGET_ARRAY_LENGTH));
    }
    void setRenderTargetArrayLength(NS::UInteger length) {
        Private::setInt(this, ISO_MTL_RPASS_RENDER_TARGET_ARRAY_LENGTH, int64_t(length));
    }
    NS::UInteger defaultRasterSampleCount() const {
        return NS::UInteger(Private::getInt(this, ISO_MTL_RPASS_DEFAULT_RASTER_SAMPLE_COUNT));
    }
    void setDefaultRasterSampleCount(NS::UInteger count) {
        Private::setInt(this, ISO_MTL_RPASS_DEFAULT_RASTER_SAMPLE_COUNT, int64_t(count));
    }
};

// MARK: Encoders

class CommandEncoder : public NS::Referencing<CommandEncoder> {
  public:
    ISOMER_MTL_LABEL_AND_DEVICE
    void endEncoding() { isomer_mtl_command_encoder_end_encoding(Private::h(this)); }
    void insertDebugSignpost(const NS::String *string) {
        isomer_mtl_command_encoder_insert_debug_signpost(Private::h(this), Private::h(string));
    }
    void pushDebugGroup(const NS::String *string) {
        isomer_mtl_command_encoder_push_debug_group(Private::h(this), Private::h(string));
    }
    void popDebugGroup() { isomer_mtl_command_encoder_pop_debug_group(Private::h(this)); }
};

class RenderCommandEncoder : public NS::Referencing<RenderCommandEncoder, CommandEncoder> {
  public:
    void setRenderPipelineState(const RenderPipelineState *state) {
        isomer_mtl_render_set_render_pipeline_state(Private::h(this), Private::h(state));
    }
    void setVertexBuffer(const Buffer *buffer, NS::UInteger offset, NS::UInteger index) {
        isomer_mtl_render_set_buffer(Private::h(this), 0, Private::h(buffer), offset, index);
    }
    void setVertexBufferOffset(NS::UInteger offset, NS::UInteger index) {
        isomer_mtl_render_set_buffer_offset(Private::h(this), 0, offset, index);
    }
    void setVertexBytes(const void *bytes, NS::UInteger length, NS::UInteger index) {
        isomer_mtl_render_set_bytes(Private::h(this), 0, bytes, length, index);
    }
    void setVertexTexture(const Texture *texture, NS::UInteger index) {
        isomer_mtl_render_set_texture(Private::h(this), 0, Private::h(texture), index);
    }
    void setVertexSamplerState(const SamplerState *sampler, NS::UInteger index) {
        isomer_mtl_render_set_sampler_state(Private::h(this), 0, Private::h(sampler), index);
    }
    void setFragmentBuffer(const Buffer *buffer, NS::UInteger offset, NS::UInteger index) {
        isomer_mtl_render_set_buffer(Private::h(this), 1, Private::h(buffer), offset, index);
    }
    void setFragmentBufferOffset(NS::UInteger offset, NS::UInteger index) {
        isomer_mtl_render_set_buffer_offset(Private::h(this), 1, offset, index);
    }
    void setFragmentBytes(const void *bytes, NS::UInteger length, NS::UInteger index) {
        isomer_mtl_render_set_bytes(Private::h(this), 1, bytes, length, index);
    }
    void setFragmentTexture(const Texture *texture, NS::UInteger index) {
        isomer_mtl_render_set_texture(Private::h(this), 1, Private::h(texture), index);
    }
    void setFragmentSamplerState(const SamplerState *sampler, NS::UInteger index) {
        isomer_mtl_render_set_sampler_state(Private::h(this), 1, Private::h(sampler), index);
    }
    void setViewport(Viewport viewport) {
        isomer_mtl_render_set_viewport(Private::h(this), viewport.originX, viewport.originY, viewport.width, viewport.height,
                                       viewport.znear, viewport.zfar);
    }
    void setScissorRect(ScissorRect rect) {
        isomer_mtl_render_set_scissor_rect(Private::h(this), rect.x, rect.y, rect.width, rect.height);
    }
    void setFrontFacingWinding(Winding winding) { isomer_mtl_render_set_front_facing_winding(Private::h(this), winding); }
    void setCullMode(CullMode mode) { isomer_mtl_render_set_cull_mode(Private::h(this), mode); }
    void setDepthClipMode(DepthClipMode mode) { isomer_mtl_render_set_depth_clip_mode(Private::h(this), mode); }
    void setDepthBias(float depthBias, float slopeScale, float clamp) {
        isomer_mtl_render_set_depth_bias(Private::h(this), depthBias, slopeScale, clamp);
    }
    void setTriangleFillMode(TriangleFillMode mode) { isomer_mtl_render_set_triangle_fill_mode(Private::h(this), mode); }
    void setBlendColor(float red, float green, float blue, float alpha) {
        isomer_mtl_render_set_blend_color(Private::h(this), red, green, blue, alpha);
    }
    void setDepthStencilState(const DepthStencilState *state) {
        isomer_mtl_render_set_depth_stencil_state(Private::h(this), Private::h(state));
    }
    void setStencilReferenceValue(uint32_t value) {
        isomer_mtl_render_set_stencil_reference_values(Private::h(this), value, value);
    }
    void setStencilReferenceValues(uint32_t front, uint32_t back) {
        isomer_mtl_render_set_stencil_reference_values(Private::h(this), front, back);
    }
    void drawPrimitives(PrimitiveType type, NS::UInteger vertexStart, NS::UInteger vertexCount) {
        drawPrimitives(type, vertexStart, vertexCount, 1, 0);
    }
    void drawPrimitives(PrimitiveType type, NS::UInteger vertexStart, NS::UInteger vertexCount, NS::UInteger instanceCount) {
        drawPrimitives(type, vertexStart, vertexCount, instanceCount, 0);
    }
    void drawPrimitives(PrimitiveType type, NS::UInteger vertexStart, NS::UInteger vertexCount, NS::UInteger instanceCount,
                        NS::UInteger baseInstance) {
        isomer_mtl_render_draw_primitives(Private::h(this), type, vertexStart, vertexCount, instanceCount, baseInstance);
    }
    void drawIndexedPrimitives(PrimitiveType type, NS::UInteger indexCount, IndexType indexType, const Buffer *indexBuffer,
                               NS::UInteger indexBufferOffset) {
        drawIndexedPrimitives(type, indexCount, indexType, indexBuffer, indexBufferOffset, 1, 0, 0);
    }
    void drawIndexedPrimitives(PrimitiveType type, NS::UInteger indexCount, IndexType indexType, const Buffer *indexBuffer,
                               NS::UInteger indexBufferOffset, NS::UInteger instanceCount) {
        drawIndexedPrimitives(type, indexCount, indexType, indexBuffer, indexBufferOffset, instanceCount, 0, 0);
    }
    void drawIndexedPrimitives(PrimitiveType type, NS::UInteger indexCount, IndexType indexType, const Buffer *indexBuffer,
                               NS::UInteger indexBufferOffset, NS::UInteger instanceCount, NS::Integer baseVertex,
                               NS::UInteger baseInstance) {
        isomer_mtl_render_draw_indexed_primitives(Private::h(this), type, indexCount, indexType, Private::h(indexBuffer),
                                                  indexBufferOffset, instanceCount, baseVertex, baseInstance);
    }
};

class BlitCommandEncoder : public NS::Referencing<BlitCommandEncoder, CommandEncoder> {
  public:
    void copyFromBuffer(const Buffer *sourceBuffer, NS::UInteger sourceOffset, const Buffer *destinationBuffer,
                        NS::UInteger destinationOffset, NS::UInteger size) {
        isomer_mtl_blit_copy_buffer_to_buffer(Private::h(this), Private::h(sourceBuffer), sourceOffset,
                                              Private::h(destinationBuffer), destinationOffset, size);
    }
    void copyFromBuffer(const Buffer *sourceBuffer, NS::UInteger sourceOffset, NS::UInteger sourceBytesPerRow,
                        NS::UInteger sourceBytesPerImage, Size sourceSize, const Texture *destinationTexture,
                        NS::UInteger destinationSlice, NS::UInteger destinationLevel, Origin destinationOrigin) {
        const uint64_t size[3] = {sourceSize.width, sourceSize.height, sourceSize.depth};
        const uint64_t origin[3] = {destinationOrigin.x, destinationOrigin.y, destinationOrigin.z};
        isomer_mtl_blit_copy_buffer_to_texture(Private::h(this), Private::h(sourceBuffer), sourceOffset, sourceBytesPerRow,
                                               sourceBytesPerImage, size, Private::h(destinationTexture), destinationSlice,
                                               destinationLevel, origin);
    }
    void copyFromTexture(const Texture *sourceTexture, NS::UInteger sourceSlice, NS::UInteger sourceLevel,
                         Origin sourceOrigin, Size sourceSize, const Buffer *destinationBuffer,
                         NS::UInteger destinationOffset, NS::UInteger destinationBytesPerRow,
                         NS::UInteger destinationBytesPerImage) {
        const uint64_t origin[3] = {sourceOrigin.x, sourceOrigin.y, sourceOrigin.z};
        const uint64_t size[3] = {sourceSize.width, sourceSize.height, sourceSize.depth};
        isomer_mtl_blit_copy_texture_to_buffer(Private::h(this), Private::h(sourceTexture), sourceSlice, sourceLevel, origin,
                                               size, Private::h(destinationBuffer), destinationOffset,
                                               destinationBytesPerRow, destinationBytesPerImage);
    }
    void copyFromTexture(const Texture *sourceTexture, NS::UInteger sourceSlice, NS::UInteger sourceLevel,
                         Origin sourceOrigin, Size sourceSize, const Texture *destinationTexture,
                         NS::UInteger destinationSlice, NS::UInteger destinationLevel, Origin destinationOrigin) {
        const uint64_t origin[3] = {sourceOrigin.x, sourceOrigin.y, sourceOrigin.z};
        const uint64_t size[3] = {sourceSize.width, sourceSize.height, sourceSize.depth};
        const uint64_t destination[3] = {destinationOrigin.x, destinationOrigin.y, destinationOrigin.z};
        isomer_mtl_blit_copy_texture_to_texture(Private::h(this), Private::h(sourceTexture), sourceSlice, sourceLevel, origin,
                                                size, Private::h(destinationTexture), destinationSlice, destinationLevel,
                                                destination);
    }
    void copyFromTexture(const Texture *sourceTexture, const Texture *destinationTexture) {
        isomer_mtl_blit_copy_texture(Private::h(this), Private::h(sourceTexture), Private::h(destinationTexture));
    }
    void fillBuffer(const Buffer *buffer, NS::Range range, uint8_t value) {
        isomer_mtl_blit_fill_buffer(Private::h(this), Private::h(buffer), range.location, range.length, value);
    }
    void generateMipmaps(const Texture *texture) { isomer_mtl_blit_generate_mipmaps(Private::h(this), Private::h(texture)); }
    void synchronizeResource(const Resource *resource) {
        isomer_mtl_blit_synchronize_resource(Private::h(this), Private::h(resource));
    }
};

// MARK: Command buffers and queues

/// A frame's drawable (CA::MetalDrawable is one): a command buffer presents
/// it, or it presents itself (a command buffer of its own). Whatever time a
/// present asks for, it is shown with the next display frame: on the web the
/// browser shows a canvas when the task that drew it ends, on OpenGL ES the
/// window swaps after the frame. presentedTime() is when its command buffer
/// completed, on CACurrentMediaTime's clock.
class Drawable : public NS::Referencing<Drawable> {
  public:
    void present() { isomer_mtl_drawable_present(Private::h(this)); }
    void presentAtTime(double presentationTime) {
        isomer_mtl_drawable_present_at_time(Private::h(this), presentationTime);
    }
    void presentAfterMinimumDuration(double duration) {
        isomer_mtl_drawable_present_after_minimum_duration(Private::h(this), duration);
    }
    NS::UInteger drawableID() const { return NS::UInteger(isomer_mtl_drawable_id(Private::h(this))); }
    double presentedTime() const { return isomer_mtl_drawable_presented_time(Private::h(this)); }
};

using CommandBufferHandler = std::function<void(CommandBuffer *)>;

namespace Private {
/// A handler called once: its std::function is freed after it runs.
inline void callHandlerOnce(void *context, IsoObject buffer) {
    auto *handler = static_cast<CommandBufferHandler *>(context);
    (*handler)(static_cast<CommandBuffer *>(buffer));
    delete handler;
}
} // namespace Private

class CommandBuffer : public NS::Referencing<CommandBuffer> {
  public:
    ISOMER_MTL_LABEL_AND_DEVICE
    CommandQueue *commandQueue() const { return Private::getObject<CommandQueue>(this, ISO_MTL_COMMAND_BUFFER_COMMAND_QUEUE); }
    CommandBufferStatus status() const { return CommandBufferStatus(Private::getInt(this, ISO_MTL_COMMAND_BUFFER_STATUS)); }
    NS::Error *error() const { return Private::getObject<NS::Error>(this, ISO_MTL_COMMAND_BUFFER_ERROR); }

    /// An encoder for a render pass (autoreleased).
    RenderCommandEncoder *renderCommandEncoder(const RenderPassDescriptor *descriptor) {
        return static_cast<RenderCommandEncoder *>(
            isomer_mtl_command_buffer_render_command_encoder(Private::h(this), Private::h(descriptor)));
    }
    BlitCommandEncoder *blitCommandEncoder() {
        return static_cast<BlitCommandEncoder *>(isomer_mtl_command_buffer_blit_command_encoder(Private::h(this)));
    }
    void commit() { isomer_mtl_command_buffer_commit(Private::h(this)); }
    /// Shows `drawable` once the buffer's work is done. Before commit():
    /// after, it is refused (and logged), as Apple's raises.
    void presentDrawable(const Drawable *drawable) {
        isomer_mtl_command_buffer_present_drawable(Private::h(this), Private::h(drawable));
    }
    /// With the next display frame, as every present is (Drawable).
    void presentDrawableAtTime(const Drawable *drawable, double presentationTime) {
        isomer_mtl_command_buffer_present_drawable_at_time(Private::h(this), Private::h(drawable), presentationTime);
    }
    void presentDrawableAfterMinimumDuration(const Drawable *drawable, double duration) {
        isomer_mtl_command_buffer_present_drawable_after_minimum_duration(Private::h(this), Private::h(drawable),
                                                                          duration);
    }
    /// Returns once the buffer has completed: at once on OpenGL ES, which
    /// completes as it commits. On WebGPU, which can't block, a buffer not
    /// yet complete stops the program: read results in a completed handler
    /// there (docs/metal_cpp.md, "Waiting").
    void waitUntilCompleted() { isomer_mtl_command_buffer_wait_until_completed(Private::h(this)); }
    void waitUntilScheduled() { isomer_mtl_command_buffer_wait_until_scheduled(Private::h(this)); }
    void addCompletedHandler(const CommandBufferHandler &handler) {
        isomer_mtl_command_buffer_add_completed_handler(Private::h(this), &Private::callHandlerOnce,
                                                        new CommandBufferHandler(handler));
    }
    void addScheduledHandler(const CommandBufferHandler &handler) {
        isomer_mtl_command_buffer_add_scheduled_handler(Private::h(this), &Private::callHandlerOnce,
                                                        new CommandBufferHandler(handler));
    }
};

/// How a queue makes a command buffer. Isomer's buffers keep what they use
/// either way, and report no encoder's status yet (errorOptions is taken).
class CommandBufferDescriptor : public NS::Referencing<CommandBufferDescriptor> {
  public:
    static CommandBufferDescriptor *alloc() {
        return Private::make<CommandBufferDescriptor>(ISO_MTL_COMMAND_BUFFER_DESCRIPTOR);
    }
    CommandBufferDescriptor *init() { return this; }
    bool retainedReferences() const { return Private::getInt(this, ISO_MTL_CBD_RETAINED_REFERENCES) != 0; }
    void setRetainedReferences(bool retained) { Private::setInt(this, ISO_MTL_CBD_RETAINED_REFERENCES, retained); }
    CommandBufferErrorOption errorOptions() const {
        return CommandBufferErrorOption(Private::getInt(this, ISO_MTL_CBD_ERROR_OPTIONS));
    }
    void setErrorOptions(CommandBufferErrorOption options) {
        Private::setInt(this, ISO_MTL_CBD_ERROR_OPTIONS, int64_t(options));
    }
};

class CommandQueue : public NS::Referencing<CommandQueue> {
  public:
    ISOMER_MTL_LABEL_AND_DEVICE
    /// A command buffer (autoreleased).
    CommandBuffer *commandBuffer() {
        return static_cast<CommandBuffer *>(isomer_mtl_command_queue_command_buffer(Private::h(this)));
    }
    CommandBuffer *commandBuffer(const CommandBufferDescriptor *descriptor) {
        return static_cast<CommandBuffer *>(
            isomer_mtl_command_queue_command_buffer_with_descriptor(Private::h(this), Private::h(descriptor)));
    }
    CommandBuffer *commandBufferWithUnretainedReferences() {
        return static_cast<CommandBuffer *>(
            isomer_mtl_command_queue_command_buffer_with_unretained_references(Private::h(this)));
    }
};

// MARK: The device

class Device : public NS::Referencing<Device> {
  public:
    NS::String *name() const { return Private::getObject<NS::String>(this, ISO_MTL_DEVICE_NAME); }
    NS::UInteger maxBufferLength() const { return NS::UInteger(Private::getInt(this, ISO_MTL_DEVICE_MAX_BUFFER_LENGTH)); }
    bool hasUnifiedMemory() const { return Private::getInt(this, ISO_MTL_DEVICE_HAS_UNIFIED_MEMORY) != 0; }
    uint64_t registryID() const { return uint64_t(Private::getInt(this, ISO_MTL_DEVICE_REGISTRY_ID)); }
    NS::UInteger currentAllocatedSize() const {
        return NS::UInteger(Private::getInt(this, ISO_MTL_DEVICE_CURRENT_ALLOCATED_SIZE));
    }
    bool supportsFamily(GPUFamily family) const { return isomer_mtl_device_supports_family(Private::h(this), family); }
    bool supportsTextureSampleCount(NS::UInteger count) const {
        return isomer_mtl_device_supports_texture_sample_count(Private::h(this), count);
    }

    // Each `new…` answers its object retained (+1).
    CommandQueue *newCommandQueue() {
        return static_cast<CommandQueue *>(isomer_mtl_device_new_command_queue(Private::h(this)));
    }
    Buffer *newBuffer(NS::UInteger length, ResourceOptions options) {
        return static_cast<Buffer *>(isomer_mtl_device_new_buffer(Private::h(this), length, options));
    }
    Buffer *newBuffer(const void *pointer, NS::UInteger length, ResourceOptions options) {
        return static_cast<Buffer *>(isomer_mtl_device_new_buffer_with_bytes(Private::h(this), pointer, length, options));
    }
    Texture *newTexture(const TextureDescriptor *descriptor) {
        return static_cast<Texture *>(isomer_mtl_device_new_texture(Private::h(this), Private::h(descriptor)));
    }
    SamplerState *newSamplerState(const SamplerDescriptor *descriptor) {
        return static_cast<SamplerState *>(isomer_mtl_device_new_sampler_state(Private::h(this), Private::h(descriptor)));
    }
    DepthStencilState *newDepthStencilState(const DepthStencilDescriptor *descriptor) {
        return static_cast<DepthStencilState *>(
            isomer_mtl_device_new_depth_stencil_state(Private::h(this), Private::h(descriptor)));
    }
    /// A library from Metal Shading Language source; NULL with `*error`
    /// (autoreleased) set where it doesn't compile.
    Library *newLibrary(const NS::String *source, const CompileOptions *options, NS::Error **error) {
        IsoObject failure = nullptr;
        auto *library = static_cast<Library *>(isomer_mtl_device_new_library_with_source(
            Private::h(this), Private::h(source), Private::h(options), &failure));
        if (error) *error = static_cast<NS::Error *>(failure);
        return library;
    }
    /// A library from data: Metal Shading Language source (UTF-8), where
    /// Apple's Metal takes a .metallib's bytes, translated as
    /// `newLibrary(source, …)` translates it. NULL with `*error`
    /// (autoreleased) set where it doesn't compile, or isn't MSL source: "a
    /// .metallib can't be loaded off Apple's platforms; ship the MSL source".
    Library *newLibrary(const dispatch_data_t data, NS::Error **error) {
        const void *bytes = nullptr;
        size_t length = 0;
        dispatch_data_t contiguous = data ? dispatch_data_create_map(data, &bytes, &length) : nullptr;
        IsoObject failure = nullptr;
        auto *library = static_cast<Library *>(
            isomer_mtl_device_new_library_with_data(Private::h(this), bytes, length, &failure));
        if (contiguous) dispatch_release(contiguous);
        if (error) *error = static_cast<NS::Error *>(failure);
        return library;
    }
    /// A library from a file's contents, as from data: MSL source where
    /// Apple's Metal takes a .metallib.
    Library *newLibrary(const NS::URL *url, NS::Error **error) {
        IsoObject failure = nullptr;
        auto *library = static_cast<Library *>(
            isomer_mtl_device_new_library_with_url(Private::h(this), Private::h(url), &failure));
        if (error) *error = static_cast<NS::Error *>(failure);
        return library;
    }
    /// A library from the file at `filepath`, as from a URL.
    Library *newLibrary(const NS::String *filepath, NS::Error **error) {
        NS::URL *url = NS::URL::alloc()->initFileURLWithPath(filepath);
        Library *library = newLibrary(url, error);
        url->release();
        return library;
    }
    RenderPipelineState *newRenderPipelineState(const RenderPipelineDescriptor *descriptor, NS::Error **error) {
        IsoObject failure = nullptr;
        auto *state = static_cast<RenderPipelineState *>(
            isomer_mtl_device_new_render_pipeline_state(Private::h(this), Private::h(descriptor), &failure));
        if (error) *error = static_cast<NS::Error *>(failure);
        return state;
    }
};

/// The device (+1), NULL where no backend is connected.
inline Device *CreateSystemDefaultDevice() { return static_cast<Device *>(isomer_mtl_create_system_default_device()); }

#undef ISOMER_MTL_LABEL_AND_DEVICE

} // namespace MTL
