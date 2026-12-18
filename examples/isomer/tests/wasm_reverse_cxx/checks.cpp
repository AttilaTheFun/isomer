#include "checks.h"

#include <cstdio>
#include <string>
#if defined(_REENTRANT)
#include <atomic>
#include <thread>
#endif

// The generated header, by its path in the workspace (rules_swift writes it
// beside the BUILD file: generated_header_name).
#include "isomer/tests/wasm_reverse_cxx/Geometry-Swift.h"

namespace {

int failures = 0;

void expect(bool condition, const char *what) {
    if (!condition) {
        std::printf("FAIL %s\n", what);
        failures += 1;
    } else {
        std::printf("pass %s\n", what);
    }
}

}  // namespace

namespace checks {

int run() {
    // A function.
    expect(Geometry::area(3, 4) == 12, "Geometry::area");

    // A struct: its initializer, a property, a method returning a struct.
    auto size = Geometry::Size::init(2.0, 3.0);
    expect(size.getArea() == 6.0, "Size.area");
    auto scaled = size.scaled(2.0);
    expect(scaled.getWidth() == 4.0 && scaled.getHeight() == 6.0, "Size.scaled(by:)");

    // A class: reference counted, shared between two C++ copies.
    auto counter = Geometry::Counter::init();
    auto same = counter;
    counter.increment(2);
    same.increment(3);
    expect(counter.getValue() == 5, "Counter shared by two copies");

    // An enum: a case, a switch, a Bool property (isLeading(), not
    // getIsLeading()).
    auto corner = Geometry::Corner::topTrailing();
    expect(!corner.isLeading(), "Corner.isLeading");
    bool matched = false;
    switch (corner) {
    case Geometry::Corner::topTrailing:
        matched = true;
        break;
    default:
        break;
    }
    expect(matched, "switch over Corner");

    // An enum with payloads: made with a case's payload, read back.
    auto outline = Geometry::Outline::square(2.5);
    expect(outline.isSquare() && outline.getSquare() == 2.5 && outline.getPerimeter() == 10.0, "Outline.square");

    // Swift's String in and out: swift::String from a C string, to a
    // std::string by its conversion operator.
    swift::String name("wasm");
    swift::String hello = Geometry::greeting(name);
    expect((std::string)hello == "Hello, wasm", "greeting(name:)");

    // An Array built in C++, an Optional back.
    auto values = swift::Array<swift::Int>::init();
    values.append(1);
    values.append(2);
    values.append(3);
    expect(Geometry::sum(values) == 6, "sum([Int])");
    expect(Geometry::maybeHalf(4).isSome() && Geometry::maybeHalf(4).getUnsafelyUnwrapped() == 2, "maybeHalf(4)");
    expect(!Geometry::maybeHalf(3).isSome(), "maybeHalf(3)");

#if defined(_REENTRANT)
    // The threads SDK: Swift called from two C++ threads at once, one
    // class instance shared between them.
    std::atomic<long> total{0};
    std::thread first([&] {
        for (int i = 0; i < 1000; i++) total += Geometry::area(2, 3);
    });
    std::thread second([&] {
        for (int i = 0; i < 1000; i++) total += Geometry::area(4, 5);
    });
    first.join();
    second.join();
    expect(total == 26000, "Swift from two C++ threads");
#endif

    return failures;
}

}  // namespace checks
