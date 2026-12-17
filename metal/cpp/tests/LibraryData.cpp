// Libraries from data, URLs and paths, written as they would be against
// Apple's metal-cpp, where the same calls load a .metallib: off Apple's
// platforms they take MSL source, and refuse a .metallib saying so.

#include "LibraryData.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>

#include <Foundation/Foundation.hpp>
#include <Metal/Metal.hpp>

static const char *kSource = R"(
#include <metal_stdlib>
using namespace metal;
vertex float4 data_v(uint id [[vertex_id]]) { return float4(float(id), 0.0, 0.0, 1.0); }
fragment float4 data_f() { return float4(0.0, 1.0, 0.0, 1.0); }
)";

/// What metal-cpp's error says.
static const char *describe(NS::Error *error) {
    return error && error->localizedDescription() ? error->localizedDescription()->utf8String() : "no error";
}

static bool says(NS::Error *error, const char *expected) {
    return error && std::strstr(describe(error), expected) != nullptr;
}

/// Whether `library` has both functions; releases it.
static bool hasBothFunctions(MTL::Library *library) {
    if (!library) return false;
    MTL::Function *vertexFunction = library->newFunction(MTLSTR("data_v"));
    MTL::Function *fragmentFunction = library->newFunction(MTLSTR("data_f"));
    bool both = vertexFunction && fragmentFunction;
    if (vertexFunction) vertexFunction->release();
    if (fragmentFunction) fragmentFunction->release();
    library->release();
    return both;
}

const char *isomer_metal_cpp_library_data_check(const char *directory) {
    static char failure[768];
    NS::AutoreleasePool *pool = NS::AutoreleasePool::alloc()->init();
    MTL::Device *device = MTL::CreateSystemDefaultDevice();
    auto finish = [&](const char *what) -> const char * {
        if (device) device->release();
        pool->release();
        return what;
    };
    if (!device) return finish("no device");
    NS::Error *error = nullptr;

    // From data: the source's bytes.
    dispatch_data_t data = dispatch_data_create(kSource, std::strlen(kSource), dispatch_get_main_queue(),
                                                DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    if (!hasBothFunctions(device->newLibrary(data, &error))) {
        std::snprintf(failure, sizeof failure, "newLibrary(dispatch_data_t): %s", describe(error));
        dispatch_release(data);
        return finish(failure);
    }
    dispatch_release(data);

    // A buffer handed over with DISPATCH_DATA_DESTRUCTOR_FREE, and one with a
    // destructor of the caller's: copied, then let go.
    size_t length = std::strlen(kSource);
    char *owned = static_cast<char *>(std::malloc(length));
    std::memcpy(owned, kSource, length);
    data = dispatch_data_create(owned, length, nullptr, DISPATCH_DATA_DESTRUCTOR_FREE);
    bool destructorCalled = false;
    dispatch_data_t withDestructor = dispatch_data_create(kSource, length, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),
                                                          [&destructorCalled] { destructorCalled = true; });
    error = nullptr;
    bool freed = hasBothFunctions(device->newLibrary(data, &error));
    bool called = hasBothFunctions(device->newLibrary(withDestructor, &error));
    dispatch_release(data);
    dispatch_release(withDestructor);
    if (!freed || !called || !destructorCalled) {
        std::snprintf(failure, sizeof failure, "newLibrary from data with a destructor: %s", describe(error));
        return finish(failure);
    }

    // From a file: by URL and by path.
    char path[512];
    std::snprintf(path, sizeof path, "%s/isomer_library_data_check.metal", directory);
    FILE *file = std::fopen(path, "wb");
    if (!file) return finish("couldn't write the source's file");
    std::fwrite(kSource, 1, std::strlen(kSource), file);
    std::fclose(file);
    NS::String *pathString = NS::String::string(path, NS::UTF8StringEncoding);
    NS::URL *url = NS::URL::fileURLWithPath(pathString);
    if (std::strcmp(url->fileSystemRepresentation(), path) != 0) {
        std::remove(path);
        return finish("NS::URL's fileSystemRepresentation isn't the path it was made with");
    }
    error = nullptr;
    bool byURL = hasBothFunctions(device->newLibrary(url, &error));
    bool byPath = byURL && hasBothFunctions(device->newLibrary(pathString, &error));
    std::remove(path);
    if (!byURL || !byPath) {
        std::snprintf(failure, sizeof failure, "newLibrary(%s): %s", byURL ? "path" : "NS::URL", describe(error));
        return finish(failure);
    }

    // A .metallib: refused, saying to ship the source.
    static const unsigned char metallib[] = {'M', 'T', 'L', 'B', 0x01, 0x80, 0x02, 0x00, 0x07, 0x00, 0x00, 0x81};
    data = dispatch_data_create(metallib, sizeof metallib, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    error = nullptr;
    MTL::Library *refused = device->newLibrary(data, &error);
    dispatch_release(data);
    if (refused) {
        refused->release();
        return finish("a .metallib's bytes made a library");
    }
    if (!says(error, "a .metallib can't be loaded off Apple's platforms; ship the MSL source") ||
        error->code() != MTL::LibraryErrorUnsupported) {
        std::snprintf(failure, sizeof failure, "a .metallib's error doesn't say to ship the source: %s", describe(error));
        return finish(failure);
    }

    // Bytes that aren't text: refused the same way.
    static const unsigned char blob[] = {0xff, 0xfe, 0x00, 0x12, 0x80, 0x81, 0xc3};
    data = dispatch_data_create(blob, sizeof blob, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    error = nullptr;
    refused = device->newLibrary(data, &error);
    dispatch_release(data);
    if (refused || !says(error, "isn't Metal Shading Language source")) {
        if (refused) refused->release();
        std::snprintf(failure, sizeof failure, "bytes that aren't text: %s", describe(error));
        return finish(failure);
    }

    // A file that isn't there.
    error = nullptr;
    refused = device->newLibrary(MTLSTR("/nonexistent/isomer/shaders.metallib"), &error);
    if (refused || !error || error->code() != MTL::LibraryErrorFileNotFound) {
        if (refused) refused->release();
        std::snprintf(failure, sizeof failure, "a missing file: %s", describe(error));
        return finish(failure);
    }
    return finish(nullptr);
}
