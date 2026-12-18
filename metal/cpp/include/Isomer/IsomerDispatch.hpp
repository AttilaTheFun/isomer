// dispatch_data_t for metal-cpp-style C++ off Apple's platforms, where
// libdispatch's headers aren't found (Metal/Metal.hpp includes this then):
// enough of libdispatch's data objects for code that loads a library from
// data (`MTL::Device::newLibrary(dispatch_data_t, NS::Error **)`) to build
// unchanged. Written for Isomer from libdispatch's public interface; the
// functions are inline C++, so they never clash with libdispatch's own in a
// program that links it.
//
// - dispatch_data_create copies the buffer, then lets it go:
//   DISPATCH_DATA_DESTRUCTOR_DEFAULT leaves it to the caller,
//   DISPATCH_DATA_DESTRUCTOR_FREE frees it, and a destructor of the caller's
//   (a lambda, as C++ has no blocks here) is called once it's copied. The
//   queue is not used.
// - dispatch_data_get_size, dispatch_data_create_map, dispatch_retain and
//   dispatch_release work as libdispatch's; dispatch_data_empty is a null
//   data object of no bytes.
// - dispatch_get_main_queue and dispatch_get_global_queue answer a queue to
//   pass to dispatch_data_create, and nothing else.

#pragma once

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <utility>

struct isomer_dispatch_data_s {
    std::atomic<long> references{1};
    size_t size = 0;
    unsigned char *bytes = nullptr;
};
typedef struct isomer_dispatch_data_s *dispatch_data_t;

struct isomer_dispatch_queue_s;
typedef struct isomer_dispatch_queue_s *dispatch_queue_t;

namespace Isomer {
/// What dispatch_data_create does with the caller's buffer once it has
/// copied it: nothing (nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT), free it
/// (DISPATCH_DATA_DESTRUCTOR_FREE), or call the caller's function.
class DispatchDataDestructor {
  public:
    DispatchDataDestructor() = default;
    DispatchDataDestructor(std::nullptr_t) {}
    template <class _Function, class = decltype(std::declval<_Function &>()())>
    DispatchDataDestructor(_Function function) : _function(std::move(function)) {}

    static DispatchDataDestructor freeBuffer() {
        DispatchDataDestructor destructor;
        destructor._free = true;
        return destructor;
    }

    void operator()(const void *buffer) const {
        if (_free) {
            std::free(const_cast<void *>(buffer));
        } else if (_function) {
            _function();
        }
    }

  private:
    std::function<void()> _function;
    bool _free = false;
};
} // namespace Isomer

#define DISPATCH_DATA_DESTRUCTOR_DEFAULT nullptr
#define DISPATCH_DATA_DESTRUCTOR_FREE (::Isomer::DispatchDataDestructor::freeBuffer())
#define DISPATCH_QUEUE_PRIORITY_DEFAULT 0
#define dispatch_data_empty (static_cast<dispatch_data_t>(nullptr))

inline dispatch_queue_t dispatch_get_main_queue() { return nullptr; }
inline dispatch_queue_t dispatch_get_global_queue(intptr_t identifier, uintptr_t flags) {
    (void)identifier;
    (void)flags;
    return nullptr;
}

/// A data object of `size` bytes copied from `buffer` (+1).
inline dispatch_data_t dispatch_data_create(const void *buffer, size_t size, dispatch_queue_t queue,
                                            const Isomer::DispatchDataDestructor &destructor) {
    (void)queue;
    auto *data = new isomer_dispatch_data_s;
    data->size = size;
    if (size) {
        data->bytes = new unsigned char[size];
        std::memcpy(data->bytes, buffer, size);
    }
    destructor(buffer);
    return data;
}

inline size_t dispatch_data_get_size(dispatch_data_t data) { return data ? data->size : 0; }

inline void dispatch_retain(dispatch_data_t data) {
    if (data) data->references.fetch_add(1);
}

inline void dispatch_release(dispatch_data_t data) {
    if (data && data->references.fetch_sub(1) == 1) {
        delete[] data->bytes;
        delete data;
    }
}

/// The data's bytes, contiguous, at `*buffer` (`*size` of them), valid
/// while the data object answered (+1) lives.
inline dispatch_data_t dispatch_data_create_map(dispatch_data_t data, const void **buffer, size_t *size) {
    if (buffer) *buffer = data ? data->bytes : nullptr;
    if (size) *size = dispatch_data_get_size(data);
    dispatch_retain(data);
    return data;
}
