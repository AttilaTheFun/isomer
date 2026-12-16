// Shared "compiled mode" driver — see run.h. The greeter is compiled to native
// code and linked in; calls go through the generated idiomatic C++ bindings
// (which layer over the shared `swift_ffi_greeter_*` C ABI — the C layer is an
// implementation detail). The Linux and Windows compiled cells are a thin
// `main` over this.
#include "run.h"

#include <cstdio>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "greeter_cpp.hpp"

namespace {

// A C++-implemented Counter passed *into* Swift: Swift calls back out through
// the generated foreign dispatcher.
class LocalCounter final : public greeter::Counter {
public:
    int64_t increment() override { return ++count_; }
    std::string label() override { return "local is at " + std::to_string(count_); }

private:
    int64_t count_ = 0;
};

}  // namespace

extern "C" int run_greeter_compiled(void) {
    int failures = 0;
    auto check = [&](bool ok, const char *what) {
        if (!ok) {
            std::fprintf(stderr, "FAIL: %s\n", what);
            ++failures;
        }
    };

    // The v1 surface: strings, scalars, bytes.
    std::string hello = greeter::greeting("compiled");
    std::printf("greeting(\"compiled\")        = %s\n", hello.c_str());
    check(hello == "Hello from Swift, compiled!", "greeting");

    int64_t sum = greeter::add(2, 40);
    std::printf("add(2, 40)                  = %lld\n", (long long)sum);
    check(sum == 42, "add");

    check(!greeter::isEven(7), "isEven");

    std::vector<uint8_t> data{1, 2, 3, 4, 250};
    check(greeter::checksum(data) == 9, "checksum");

    // Foundation's Data crosses as std::vector<uint8_t>, both ways: empty,
    // small and about a megabyte.
    struct ReversingSink final : greeter::DataSink {
        std::vector<uint8_t> store(const std::vector<uint8_t> &bytes) override {
            return std::vector<uint8_t>(bytes.rbegin(), bytes.rend());
        }
    };
    for (size_t count : {size_t(0), size_t(5), size_t(1) << 20}) {
        std::vector<uint8_t> bytes(count);
        for (size_t i = 0; i < count; ++i) bytes[i] = uint8_t(i * 13 + 1);
        std::vector<uint8_t> reversed(bytes.rbegin(), bytes.rend());
        check(greeter::reversedData(bytes) == reversed, "reversedData");
        auto made = greeter::makeData((int64_t)count);
        check(made.size() == count && (count == 0 || made[count - 1] == uint8_t((count - 1) * 7)), "makeData");
        check(greeter::packetSize(greeter::Packet{bytes, "p"}) == (int64_t)count, "Data struct field in");
        check(greeter::makePacket((int64_t)count).payload.size() == count, "Data struct field out");
        check(greeter::makeDataReverser()(bytes) == reversed, "Data through a closure");
        check(greeter::roundTripData(std::make_shared<ReversingSink>(), (int64_t)count), "Data through a C++ interface");
    }

    // Structs cross as field-wise copies.
    greeter::TextMetrics metrics = greeter::measure("hi", 10.0);
    std::printf("measure(\"hi\", 10).label     = %s\n", metrics.label.c_str());
    check(metrics.label == "HI", "measure");
    check(greeter::area(metrics) > 0, "area");

    // Interfaces: Swift-owned out, C++-implemented in.
    auto counter = greeter::makeCounter("native");
    counter->increment();
    std::string described = greeter::describe(counter);
    std::printf("describe(swift counter)     = %s\n", described.c_str());
    check(described == "counter says: native is at 1", "describe swift-owned");

    auto local = std::make_shared<LocalCounter>();
    local->increment();
    local->increment();
    std::string localDescribed = greeter::describe(local);
    std::printf("describe(local counter)     = %s\n", localDescribed.c_str());
    check(localDescribed == "counter says: local is at 2", "describe foreign");

    // Throwing bridges as swiftffi::Result.
    auto parsed = greeter::parseNumber("41");
    check(parsed.ok() && parsed.value() == 41, "parseNumber ok");
    auto notNumber = greeter::parseNumber("nope");
    check(!notNumber.ok(), "parseNumber err");

    // --- Bridge v2 ---------------------------------------------------------

    // Generics: real C++ templates, monomorphic per call site, erased to the
    // wire encoding underneath (no generics in the C ABI).
    check(greeter::choose<int64_t>(1, 2, false) == 1, "choose<int64_t>");
    check(greeter::choose<std::string>("a", "b", true) == "b", "choose<string>");
    // Containers cross generic positions via the LIST composite (the same
    // convention Swift's Result/Array/Dictionary+Bridgeable conformances use).
    check(greeter::choose<std::vector<int64_t>>({1, 2}, {3}, false) ==
              std::vector<int64_t>({1, 2}),
          "choose<vector<int64_t>>");
    check(greeter::choose<std::map<std::string, int64_t>>(
              {{"a", 1}, {"b", 2}}, {}, false) ==
              std::map<std::string, int64_t>({{"a", 1}, {"b", 2}}),
          "choose<map<string,int64_t>>");
    greeter::TextMetrics other{1.0, 2.0, "OTHER"};
    check(greeter::choose<greeter::TextMetrics>(metrics, other, true).label == "OTHER",
          "choose<TextMetrics>");

    // Callback closures (want b).
    int64_t tripled = greeter::transform(14, [](int64_t v) { return v * 3; });
    std::printf("transform(14, *3)           = %lld\n", (long long)tripled);
    check(tripled == 42, "transform closure");

    std::string listed = greeter::renderList(3, [](int64_t i) {
        return "item" + std::to_string(i);
    });
    std::printf("renderList(3)               = %s\n", listed.c_str());
    check(listed == "item1, item2, item3", "renderList closure");

    // Returned Swift closures: std::functions owning the closure handle
    // (released with the last copy).
    std::function<std::string()> greet = greeter::expensiveGreeting("cpp");
    std::string computed = greet();
    std::printf("expensiveGreeting()()       = %s\n", computed.c_str());
    check(computed.find("Expensively greeting cpp") == 0, "returned closure");
    check(greet() != computed, "each call runs the Swift closure again");
    {
        auto accumulate = greeter::makeAccumulator(10);
        auto copy = accumulate;  // copies share the one Swift closure
        check(accumulate(5) == 15 && copy(5) == 20, "closure state shared by copies");
    }
    auto halve = greeter::makeHalver();
    check(halve(42) == 21, "throwing closure ok");
    bool threw = false;
    try {
        halve(7);
    } catch (const swiftffi::SwiftError &error) {
        threw = std::string(error.what()) == "7 is odd";
    }
    check(threw, "throwing closure surfaces SwiftError");
    check(greeter::makeMeasurer(10.0)("hi").label == "HI", "closure returning a struct");
    check(greeter::makeToner()("cpp", "formal") == "Good day, cpp.", "closure taking an enum");

    // Closures as interface method parameters, both ways.
    auto ticker = greeter::makeTicker();
    std::string ticked = ticker->tick(3, [](int64_t i) { return "cpp" + std::to_string(i); });
    std::printf("ticker->tick(3)             = %s\n", ticked.c_str());
    check(ticked == "cpp1 cpp2 cpp3", "C++ closure into a Swift-owned method");
    struct LocalTicker final : greeter::Ticker {
        std::function<std::string(int64_t)> kept;
        std::string tick(int64_t times, std::function<std::string(int64_t)> onTick) override {
            kept = onTick;
            std::string out;
            for (int64_t i = 1; i <= times; ++i) out += (i > 1 ? " " : "") + onTick(i);
            return out;
        }
    };
    auto localTicker = std::make_shared<LocalTicker>();
    std::string driven = greeter::driveTicker(localTicker, 2);
    std::printf("driveTicker(local, 2)       = %s\n", driven.c_str());
    check(driven == "swift tick 1 swift tick 2 (2 calls)", "Swift closure into a C++ method");
    check(localTicker->kept && localTicker->kept(9) == "swift tick 9", "a kept Swift closure still works");

    // Enums cross by raw value (string-raw -> std::string in C++).
    std::string toned = greeter::tonedGreeting("cpp", "cheerful");
    std::printf("tonedGreeting(cheerful)     = %s\n", toned.c_str());
    check(toned == "Hey hey, cpp!", "tonedGreeting enum");

    // Result<T, Error> as a first-class value (want a).
    check(greeter::describeOutcome(swiftffi::Result<int64_t>::success(7)) == "ok(7)",
          "describeOutcome ok");
    std::string errDescribed =
        greeter::describeOutcome(swiftffi::Result<int64_t>::failure("boom"));
    check(errDescribed.rfind("err(", 0) == 0, "describeOutcome err");

    if (failures) {
        std::fprintf(stderr, "FAIL: %d greeter call(s) returned unexpected values\n", failures);
        return 1;
    }
    std::printf("OK: the greeter ran as natively-linked Swift behind idiomatic C++.\n");
    return 0;
}
