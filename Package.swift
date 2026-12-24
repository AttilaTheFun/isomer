// swift-tools-version:6.0
// Isomer's Swift libraries as a Swift package, beside its Bazel module: an
// application lists isomer in its own Package.swift, and
// rules_swift_package_manager resolves Isomer's Swift (and SwiftProtobuf,
// swift-syntax and the rest) in the application's one graph. The Bazel
// module keeps what isn't Swift libraries: the application macros, the
// platform hosts and runtimes, swift_ffi's generators, the toolchains.
//
// Pinned by revision, the release's tag or a commit
// (`.package(url: "https://github.com/AttilaTheFun/isomer.git", revision: "v0.43.1")`):
// swift-syntax is taken by branch, as swift-foundation takes it, which
// SwiftPM allows only beneath a revision pin.
//
// Foundation is the Swift SDK's on every platform (since 0.56): on Android
// and the web Isomer's Swift SDKs carry Isomer's Foundation, FoundationNetworking,
// IsomerFoundation, CoreGraphics and Combine (AttilaTheFun/isomer_hermetic_toolchains;
// docs/hermetic_toolchains.md), so no target here depends on a Foundation
// and `import Foundation` anywhere is the SDK's. Linux and Windows keep the
// toolchain's corelibs Foundation, with Isomer's CoreGraphics and Combine
// from here beside it, until their SDKs carry Isomer's too. On Apple
// platforms an application uses Apple's frameworks.
import CompilerPluginSupport
import PackageDescription

// The platforms without Apple's frameworks, where Isomer's of the same names
// stand in.
let offApple: [Platform] = [.android, .wasi, .linux, .windows]

// Where the Swift SDK's Foundation is corelibs', which has no CoreGraphics
// or Combine: Isomer's are built here. (On Android and the web Isomer's
// Swift SDKs carry them.)
let corelibsFoundation: [Platform] = [.linux, .windows]

let package = Package(
    name: "isomer",
    // Where Isomer's own modules build on Apple platforms (an app compiled
    // against Isomer's frameworks: iOS 16). The frameworks build only off
    // Apple.
    platforms: [.macOS("13"), .iOS("16")],
    products: [
        // Linux's and Windows' (the Swift SDKs carry them elsewhere).
        .library(name: "CoreGraphics", targets: ["CoreGraphics"]),
        .library(name: "Combine", targets: ["Combine"]),
        .library(name: "IsomerSwiftUI", targets: ["IsomerSwiftUI"]),
        .library(name: "CoreTransferable", targets: ["CoreTransferable"]),
        .library(name: "IsomerCoreTransferable", targets: ["IsomerCoreTransferable"]),
        .library(name: "UniformTypeIdentifiers", targets: ["UniformTypeIdentifiers"]),
        .library(name: "ImageIO", targets: ["ImageIO"]),
        // Isomer's SwiftUI and the frameworks over it, by their real names
        // (what Isomer's own modules import), and under Apple's names for an
        // application: façades re-exporting them (shared/facades).
        .library(name: "IsomerSwiftUICore", targets: ["IsomerSwiftUICore"]),
        .library(name: "IsomerPhotosUI", targets: ["IsomerPhotosUI"]),
        .library(name: "IsomerQuickLook", targets: ["IsomerQuickLook"]),
        .library(name: "SwiftUI", targets: ["SwiftUI"]),
        .library(name: "PhotosUI", targets: ["PhotosUI"]),
        .library(name: "QuickLook", targets: ["QuickLook"]),
        // Core Location off Apple, and the provider beneath it.
        .library(name: "CoreLocation", targets: ["CoreLocation"]),
        .library(name: "IsomerCoreLocation", targets: ["IsomerCoreLocation"]),
        .library(name: "MapKit", targets: ["MapKit"]),
        .library(name: "_MapKit_SwiftUI", targets: ["_MapKit_SwiftUI"]),
        .library(name: "AVFoundation", targets: ["AVFoundation"]),
        .library(name: "IsomerAVFoundation", targets: ["IsomerAVFoundation"]),
        // On Apple platforms: what Isomer adds to Apple's frameworks (below).
        .library(name: "Isomer", targets: ["Isomer"]),
        // On Apple platforms: Isomer's map view, beside the Isomer module
        // (which doesn't re-export it).
        .library(name: "IsomerMapKit", targets: ["IsomerMapKit"]),
        // Driving and serving an app (drive/, docs/drive_plan.md).
        .library(name: "IsomerWire", targets: ["IsomerWire"]),
        .library(name: "IsomerServing", targets: ["IsomerServing"]),
        .library(name: "IsomerProcessTransport", targets: ["IsomerProcessTransport"]),
        .library(name: "IsomerWebSocketTransport", targets: ["IsomerWebSocketTransport"]),
        .library(name: "IsomerGRPCTransport", targets: ["IsomerGRPCTransport"]),
        .library(name: "IsomerRemote", targets: ["IsomerRemote"]),
        .library(name: "IsomerDriver", targets: ["IsomerDriver"]),
        .executable(name: "iso", targets: ["iso"]),
    ],
    dependencies: [
        // SwiftUI's macros (@State, @Entry): swift-syntax as swift-foundation
        // takes it, by its branch, so an application whose graph has
        // swift-foundation too resolves one (SwiftPM reconciles no other
        // requirement on it); the commit is Package.resolved's.
        .package(url: "https://github.com/swiftlang/swift-syntax", branch: "release/6.4.x"), // as swift-foundation
        // The render tree's wire format (shared/wire/tree.proto).
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.38.1"),
        // Driving an app remotely: gRPC Swift 2 over HTTP/2, and SwiftNIO's
        // WebSockets for clients without gRPC. gRPC Swift 2 marks its API
        // available from macOS 15 and iOS 18 rather than raising a package
        // minimum, so this package keeps macOS 13 and iOS 16; the gRPC
        // transport's API carries the same marks.
        .package(url: "https://github.com/grpc/grpc-swift-2.git", from: "2.4.3"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", from: "2.10.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    ],
    targets: [
        // Isomer's CoreGraphics and Combine beside Linux's and Windows'
        // corelibs Foundation. The copies Isomer's Swift SDKs carry for
        // Android and the web are isomer_hermetic_toolchains' (Isomer/Sources):
        // a change here goes there too, until those platforms' SDKs carry
        // them as well.
        .target(
            name: "CoreGraphics",
            path: "core_graphics",
            exclude: ["BUILD.bazel", "tests"],
            swiftSettings: [
                // The toolchain's corelibs Foundation declares CGFloat and the
                // geometry types there (AGENTS.md).
                .define("ISOMER_CORELIBS_FOUNDATION", .when(platforms: corelibsFoundation)),
            ]
        ),
        .target(
            name: "Combine",
            path: "frameworks/combine",
            exclude: ["BUILD.bazel", "tests"]
        ),
        // The modules SwiftUI stands on, off Apple: what Isomer's SwiftUI
        // reads of its host and runtime (IsomerSwiftUI: the render tree's wire
        // format, shared/wire/tree.proto, generated as it builds), CoreTransferable,
        // UniformTypeIdentifiers and ImageIO under Apple's names.
        .target(
            name: "IsomerSwiftUI",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "shared/isomer_swift_ui",
            exclude: ["BUILD.bazel"],
            // tree.proto's Swift, generated as it builds (swift-protobuf-config.json);
            // Bazel's, which runs no plugin: //shared/isomer_swift_ui:tree_messages.
            plugins: [.plugin(name: "SwiftProtobufPlugin", package: "swift-protobuf")]
        ),
        .target(
            name: "IsomerCoreTransferable",
            dependencies: [.target(name: "UniformTypeIdentifiers", condition: .when(platforms: offApple))],
            path: "frameworks/core_transferable",
            exclude: ["BUILD.bazel", "tests"]
        ),
        .target(
            name: "CoreTransferable",
            dependencies: ["IsomerCoreTransferable"],
            path: "shared/facades/CoreTransferable"
        ),
        .target(
            name: "UniformTypeIdentifiers",
            path: "frameworks/uniform_type_identifiers",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "ImageIO",
            path: "shared/image_io",
            exclude: ["BUILD.bazel"]
        ),
        // Core Location under Apple's name (frameworks/core_location), over
        // the location provider a platform's runtime or the app installs
        // (IsomerCoreLocation).
        .target(
            name: "IsomerCoreLocation",
            path: "shared/isomer_core_location",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "CoreLocation",
            dependencies: ["IsomerCoreLocation"],
            path: "frameworks/core_location",
            exclude: ["BUILD.bazel", "tests"]
        ),
        // Region values and SwiftUI camera requests belong to separate modules.
        // Apple clients use the SDK's MapKit and cross-import overlay.
        .target(
            name: "MapKit",
            dependencies: [
                .target(name: "CoreLocation", condition: .when(platforms: offApple)),
            ],
            path: "frameworks/map_kit/base"
        ),
        .target(
            name: "_MapKit_SwiftUI",
            dependencies: [
                .target(name: "CoreLocation", condition: .when(platforms: offApple)),
                .target(name: "MapKit", condition: .when(platforms: offApple)),
                .target(name: "IsomerSwiftUICore", condition: .when(platforms: offApple)),
            ],
            path: "frameworks/map_kit/overlay"
        ),
        // AVFoundation's audio input under Apple's name
        // (frameworks/av_foundation), over the microphone a platform's
        // runtime or the app installs (IsomerAVFoundation).
        .target(
            name: "IsomerAVFoundation",
            path: "shared/isomer_av_foundation",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "AVFoundation",
            dependencies: ["IsomerAVFoundation"],
            path: "frameworks/av_foundation",
            exclude: ["BUILD.bazel", "tests"]
        ),
        // SwiftUI's macros, expanded as Apple's plugin expands them
        // (swift_ui_macros/).
        .macro(
            name: "IsomerSwiftUIMacros",
            dependencies: [
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftDiagnostics", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
            ],
            path: "swift_ui_macros",
            sources: ["library", "plugin"]
        ),
        // Isomer's SwiftUI: the core and the component renderers, the same
        // on every platform off Apple. The hosts and the GPU renderer that
        // plug into it are isomer's Bazel module's (each platform's
        // libraries/swift_ui).
        .target(
            name: "IsomerSwiftUICore",
            dependencies: [
                "IsomerSwiftUI",
                "IsomerSwiftUIMacros",
                // Apple's frameworks of these names on a Mac (the headless
                // and terminal hosts): Isomer's elsewhere.
                .target(name: "IsomerCoreTransferable", condition: .when(platforms: offApple)),
                .target(name: "UniformTypeIdentifiers", condition: .when(platforms: offApple)),
                .target(name: "ImageIO", condition: .when(platforms: offApple)),
                .target(name: "CoreGraphics", condition: .when(platforms: corelibsFoundation)),
                .target(name: "Combine", condition: .when(platforms: corelibsFoundation)),
            ],
            path: "shared",
            exclude: ["swift_ui_core/BUILD.bazel"],
            sources: [
                "swift_ui_core",
                "renderers/PathRaster.swift",
                "renderers/Renderers.swift",
                "renderers/TreeDecoder.swift",
                "renderers/TreeEncoder.swift",
                // Linux's and Windows' Foundation (the toolchain's) has no
                // FileWrapper, which FileDocument hands over: compiled into
                // SwiftUI there (the file says when). Isomer's Foundation, the
                // SDK's on Android and the web, has its own.
                "swift_ui_corelibs",
            ],
            swiftSettings: [
                .enableExperimentalFeature("Extern"),
                .define("ISOMER_SWIFTUI"),
            ]
        ),
        // `SwiftUI` for an application: the façade over the core.
        .target(
            name: "SwiftUI",
            dependencies: ["IsomerSwiftUICore"],
            path: "shared/facades/SwiftUI"
        ),
        .target(
            name: "IsomerPhotosUI",
            dependencies: [
                "IsomerSwiftUICore",
                .target(name: "IsomerCoreTransferable", condition: .when(platforms: offApple)),
                .target(name: "UniformTypeIdentifiers", condition: .when(platforms: offApple)),
            ],
            path: "frameworks/photos_ui",
            exclude: ["BUILD.bazel"]
        ),
        // QuickLook's SwiftUI preview (`quickLookPreview`), over Isomer's
        // SwiftUI, as Apple declares it in QuickLook's SwiftUI overlay.
        .target(
            name: "PhotosUI",
            dependencies: ["IsomerPhotosUI"],
            path: "shared/facades/PhotosUI"
        ),
        .target(
            name: "IsomerQuickLook",
            dependencies: ["IsomerSwiftUICore"],
            path: "frameworks/quick_look",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "QuickLook",
            dependencies: ["IsomerQuickLook"],
            path: "shared/facades/QuickLook"
        ),
        // The Isomer module on Apple platforms, for an app on Apple's SwiftUI:
        // what Isomer adds beside Apple's frameworks (Platform, Clipboard,
        // SecureStore, WebView, VideoPlayer, MetalView, the platform
        // modifiers, JSON, the Mac's stand-ins for iOS's API), as the Bazel
        // module's //apple/libraries/swift_ui builds it, without its umbrella
        // over Isomer's own modules (shared/isomer/Exports.swift). Off Apple
        // the Isomer module is the Bazel module's, over Isomer's SwiftUI and a
        // platform's host.
        .target(
            name: "Isomer",
            path: ".",
            // Everything but apple/ and shared/: the examples' bundles
            // (.lproj, asset catalogs) would otherwise be this target's
            // resources.
            exclude: [
                ".github", "android", "benchmarks", "cli", "core_graphics", "docs", "drive", "examples",
                "foundation", "frameworks", "headless", "linux", "metal", "swift_ffi",
                "swift_map", "swift_ui_macros", "tests", "third_party", "tools",
                "wasm", "web", "windows", "xplat",
            ],
            sources: [
                "apple/libraries/swift_ui/AppleAppPackages.swift",
                "apple/libraries/swift_ui/AppleClipboard.swift",
                "apple/libraries/swift_ui/AppleMacStandIns.swift",
                "apple/libraries/swift_ui/AppleMetalView.swift",
                "apple/libraries/swift_ui/AppleScreenshot.swift",
                "apple/libraries/swift_ui/AppleShake.swift",
                "apple/libraries/swift_ui/AppleWebView.swift",
                "apple/libraries/swift_ui/IsomerBridge.swift",
                "apple/libraries/swift_ui/SwiftUIShim.swift",
                "shared/swift_ui_extensions/JSON.swift",
                "shared/swift_ui_extensions/SecureStore.swift",
                "shared/swift_ui_extensions/TextContainer.swift",
            ]
        ),
        // IsomerMapKit on Apple platforms: Isomer's map view (`Map`, its
        // camera and overlays), a module of its own that the Isomer module
        // doesn't re-export, as the Bazel module's //apple/libraries/isomer_map_kit
        // builds it, without SwiftMap (Map is its placeholder here). Off Apple
        // IsomerMapKit is the Bazel module's (shared/isomer_map_kit).
        .target(
            name: "IsomerMapKit",
            path: "apple/libraries/isomer_map_kit",
            exclude: ["BUILD.bazel"]
        ),
        // Driving and serving an app (drive/, docs/drive_plan.md): the
        // messages (shared/wire's protos, generated as they build), the services
        // apart from any transport (IsomerServing: builds wherever Isomer
        // does), the transports (standard input and output or a Unix socket;
        // WebSockets; gRPC Swift 2), a client by URL (IsomerRemote), the
        // driver an app serves (IsomerDriver), and the `isomer` CLI.
        .target(
            name: "IsomerWire",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "shared/wire/swift",
            exclude: ["BUILD.bazel"],
            // session.proto's and headless.proto's Swift, generated as it builds
            // (swift-protobuf-config.json); Bazel's: //shared/wire/swift:messages.
            plugins: [.plugin(name: "SwiftProtobufPlugin", package: "swift-protobuf")]
        ),
        .target(
            name: "IsomerServing",
            dependencies: [
                "IsomerWire",
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "drive/serving",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "IsomerProcessTransport",
            dependencies: ["IsomerServing", "IsomerWire"],
            path: "drive/process",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "IsomerWebSocketTransport",
            dependencies: [
                "IsomerServing",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ],
            path: "drive/websocket",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "IsomerGRPCTransport",
            dependencies: [
                "IsomerServing",
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCNIOTransportHTTP2", package: "grpc-swift-nio-transport"),
            ],
            path: "drive/grpc",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "IsomerRemote",
            dependencies: [
                "IsomerServing",
                "IsomerWire",
                "IsomerProcessTransport",
                "IsomerWebSocketTransport",
                "IsomerGRPCTransport",
            ],
            path: "drive/remote",
            exclude: ["BUILD.bazel"]
        ),
        .target(
            name: "IsomerDriver",
            dependencies: ["IsomerServing", "IsomerWire", "IsomerSwiftUI", "IsomerSwiftUICore"],
            path: "drive/driver",
            exclude: ["BUILD.bazel"]
        ),
        .executableTarget(
            name: "iso",
            dependencies: [
                "IsomerGRPCTransport",
                "IsomerRemote",
                "IsomerServing",
                "IsomerWebSocketTransport",
                "IsomerWire",
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "xplat/iso",
            exclude: ["BUILD.bazel"]
        ),
    ],
    // Swift 5 language mode, as isomer's Bazel targets build (those that
    // opt into 6 say so).
    swiftLanguageModes: [.v5]
)
