// Foundation for metal-cpp-style C++ off Apple's platforms: NS::Object's
// reference counting, NS::String, NS::URL, NS::Error, NS::AutoreleasePool,
// NS::Range and NS::SharedPtr, over Isomer's Metal (metal/cpp/c/IsomerMetalC.h).
//
// Provenance: written for Isomer from the public interface of Apple's
// metal-cpp (its documentation and published API: namespace NS, class and
// member names, signatures, ownership rules), so that C++ written against
// metal-cpp compiles unchanged. No part of metal-cpp's headers is copied:
// theirs send Objective-C messages, and these call Isomer's C ABI. On Apple's
// platforms, use Apple's metal-cpp; these headers are for the others.
//
// What isn't here isn't implemented: a call to it fails to compile, rather
// than at run time. docs/metal_cpp.md lists what is.

#pragma once

#include <cstddef>
#include <cstdint>
#include <utility>

#include "IsomerMetalC.h"

// metal-cpp asks one translation unit to define NS_PRIVATE_IMPLEMENTATION
// and MTL_PRIVATE_IMPLEMENTATION before including it; everything here is
// inline, so they may be defined or not.

namespace NS {

using UInteger = uintptr_t;
using Integer = intptr_t;
using TimeInterval = double;

static const UInteger UIntegerMax = UINTPTR_MAX;
static const Integer IntegerMax = INTPTR_MAX;
static const Integer IntegerMin = INTPTR_MIN;
static const Integer NotFound = IntegerMax;

enum StringEncoding : UInteger {
    ASCIIStringEncoding = 1,
    UTF8StringEncoding = 4,
};

struct Range {
    Range() = default;
    Range(UInteger loc, UInteger len) : location(loc), length(len) {}
    static Range Make(UInteger loc, UInteger len) { return Range(loc, len); }
    UInteger maxRange() const { return location + length; }
    bool equal(const Range &other) const { return location == other.location && length == other.length; }

    UInteger location = 0;
    UInteger length = 0;
};

namespace Private {
inline IsoObject handle(const void *object) { return const_cast<void *>(object); }
// What alloc() answers: init() makes the object (a placeholder no call but
// init() may be given, as an Objective-C allocation is).
struct Unallocated {};
inline Unallocated *unallocated() {
    static Unallocated placeholder;
    return &placeholder;
}
} // namespace Private

/// An object of Isomer's Metal or Foundation, never made or destroyed in
/// C++: its pointer is the object's handle, counted by its retains.
template <class _Class, class _Base> class Referencing;

class _IsomerRoot {
  protected:
    _IsomerRoot() = delete;
    _IsomerRoot(const _IsomerRoot &) = delete;
    ~_IsomerRoot() = delete;
    _IsomerRoot &operator=(const _IsomerRoot &) = delete;
};

template <class _Class, class _Base = class Object> class Referencing : public _Base {
  public:
    _Class *retain() { return static_cast<_Class *>(isomer_ns_retain(Private::handle(this))); }
    void release() { isomer_ns_release(Private::handle(this)); }
    _Class *autorelease() { return static_cast<_Class *>(isomer_ns_autorelease(Private::handle(this))); }
    UInteger retainCount() const { return static_cast<UInteger>(isomer_ns_retain_count(Private::handle(this))); }
};

class Object : public Referencing<Object, _IsomerRoot> {};

template <class _Class, class _Base = Object> class Copying : public Referencing<_Class, _Base> {
  public:
    _Class *copy() const { return static_cast<_Class *>(isomer_mtl_descriptor_copy(Private::handle(this))); }
};

class String : public Referencing<String> {
  public:
    /// A string of `cString` (autoreleased); nullptr for a nullptr.
    static String *string(const char *cString, StringEncoding encoding) {
        (void)encoding;
        if (!cString) return nullptr;
        return static_cast<String *>(isomer_ns_autorelease(isomer_ns_string_create(cString)));
    }
    static String *alloc() { return reinterpret_cast<String *>(Private::unallocated()); }
    /// The string (+1), as alloc()->init(…) makes it; nullptr for a nullptr.
    String *init(const char *cString, StringEncoding encoding) {
        (void)encoding;
        return static_cast<String *>(isomer_ns_string_create(cString));
    }

    const char *utf8String() const { return isomer_ns_string_utf8(Private::handle(this)); }
    const char *cString(StringEncoding encoding) const {
        (void)encoding;
        return utf8String();
    }
    UInteger length() const { return static_cast<UInteger>(isomer_ns_string_length(Private::handle(this))); }
    UInteger lengthOfBytes(StringEncoding encoding) const;
    bool isEqualToString(const String *other) const;
};

inline UInteger String::lengthOfBytes(StringEncoding) const {
    UInteger count = 0;
    for (const char *byte = utf8String(); *byte; ++byte) ++count;
    return count;
}

inline bool String::isEqualToString(const String *other) const {
    if (!other) return false;
    const char *a = utf8String();
    const char *b = other->utf8String();
    while (*a && *a == *b) {
        ++a;
        ++b;
    }
    return *a == *b;
}

using ErrorDomain = String *;

class Error : public Referencing<Error> {
  public:
    Integer code() const { return static_cast<Integer>(isomer_ns_error_code(Private::handle(this))); }
    ErrorDomain domain() const { return static_cast<String *>(isomer_ns_error_domain(Private::handle(this))); }
    String *localizedDescription() const {
        return static_cast<String *>(isomer_ns_error_localized_description(Private::handle(this)));
    }
};

/// A URL: a file's, for `MTL::Device::newLibrary(const NS::URL *, …)`.
class URL : public Referencing<URL> {
  public:
    /// A file's URL for `path` (autoreleased).
    static URL *fileURLWithPath(const String *path) {
        return static_cast<URL *>(isomer_ns_autorelease(isomer_ns_url_create_file(Private::handle(path))));
    }
    static URL *alloc() { return reinterpret_cast<URL *>(Private::unallocated()); }
    /// The URL `string` says (+1); nullptr where it says none.
    URL *init(const String *string) { return static_cast<URL *>(isomer_ns_url_create(Private::handle(string))); }
    /// A file's URL for `path` (+1).
    URL *initFileURLWithPath(const String *path) {
        return static_cast<URL *>(isomer_ns_url_create_file(Private::handle(path)));
    }
    /// A file URL's path (empty for another URL), valid while the URL lives.
    const char *fileSystemRepresentation() const {
        return isomer_ns_url_file_system_representation(Private::handle(this));
    }
};

class AutoreleasePool : public Referencing<AutoreleasePool> {
  public:
    static AutoreleasePool *alloc() { return reinterpret_cast<AutoreleasePool *>(Private::unallocated()); }
    /// The pool, made innermost (+1). Its release drains it.
    AutoreleasePool *init() { return static_cast<AutoreleasePool *>(isomer_ns_autorelease_pool_push()); }
    void drain() { isomer_ns_autorelease_pool_pop(Private::handle(this)); }
    static void addObject(Object *object) { isomer_ns_autorelease(Private::handle(object)); }
};

/// metal-cpp's shared pointer: one reference held for as long as it lives.
template <class _Class> class SharedPtr {
  public:
    SharedPtr() = default;
    SharedPtr(const SharedPtr &other) : _object(other._object) {
        if (_object) _object->retain();
    }
    SharedPtr(SharedPtr &&other) noexcept : _object(other._object) { other._object = nullptr; }
    template <class _Other> SharedPtr(const SharedPtr<_Other> &other) : _object(other.get()) {
        if (_object) _object->retain();
    }
    ~SharedPtr() {
        if (_object) _object->release();
    }
    SharedPtr &operator=(const SharedPtr &other) {
        if (this != &other) {
            if (other._object) other._object->retain();
            if (_object) _object->release();
            _object = other._object;
        }
        return *this;
    }
    SharedPtr &operator=(SharedPtr &&other) noexcept {
        if (this != &other) {
            if (_object) _object->release();
            _object = other._object;
            other._object = nullptr;
        }
        return *this;
    }

    _Class *get() const { return _object; }
    _Class *operator->() const { return _object; }
    explicit operator bool() const { return _object != nullptr; }
    void reset() {
        if (_object) _object->release();
        _object = nullptr;
    }
    _Class *detach() {
        _Class *object = _object;
        _object = nullptr;
        return object;
    }

    template <class _T> friend SharedPtr<_T> TransferPtr(_T *object);
    template <class _T> friend SharedPtr<_T> RetainPtr(_T *object);

  private:
    _Class *_object = nullptr;
};

/// Takes `object`'s reference (a `new…`'s +1).
template <class _Class> SharedPtr<_Class> TransferPtr(_Class *object) {
    SharedPtr<_Class> shared;
    shared._object = object;
    return shared;
}

/// Adds a reference to `object` (an autoreleased or borrowed one).
template <class _Class> SharedPtr<_Class> RetainPtr(_Class *object) {
    SharedPtr<_Class> shared;
    shared._object = object;
    if (object) object->retain();
    return shared;
}

template <class _A, class _B> bool operator==(const SharedPtr<_A> &a, const SharedPtr<_B> &b) { return a.get() == b.get(); }
template <class _A, class _B> bool operator!=(const SharedPtr<_A> &a, const SharedPtr<_B> &b) { return a.get() != b.get(); }

} // namespace NS

/// A string constant (made once, kept for good), as metal-cpp's MTLSTR.
#define MTLSTR(literal)                                                                                                \
    ([]() -> NS::String * {                                                                                            \
        static NS::String *string = NS::String::alloc()->init(literal, NS::UTF8StringEncoding);                       \
        return string;                                                                                                 \
    }())
