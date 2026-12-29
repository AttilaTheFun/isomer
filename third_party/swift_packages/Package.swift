// swift-tools-version: 5.9
// isomer's own SwiftPM graph, which rules_swift_package_manager consumes:
// isomer's package itself (the root Package.swift: SwiftUI, the frameworks
// and the rest of Isomer's Swift) and what it depends on. An application's
// graph lists isomer by its release instead, and the same repositories come
// from it.
import PackageDescription

let package = Package(
    name: "isomer_swift_packages",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../.."),
        // The rest is what the examples and the benchmarks list too, here so
        // that the three modules name the same packages at the same versions:
        // what one has fetched, the others then take from Bazel's cache
        // (tools/ci/check_package_lists.swift).
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.39.0"),
        .package(url: "https://github.com/grpc/grpc-swift-2.git", exact: "2.4.4"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf.git", exact: "2.4.1"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", exact: "2.12.0"),
        .package(url: "https://github.com/AttilaTheFun/swift_sql.git", exact: "0.35.0"),
        .package(url: "https://github.com/AttilaTheFun/shireworks_kit.git", exact: "0.3.0"),
        .package(url: "https://github.com/AttilaTheFun/build_tools.git", exact: "0.16.0"),
    ]
)
