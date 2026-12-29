@testable import AppleModuleChecks
import Foundation

let check = AppleModuleCheck(features: ["Catalog"], host: "Host", entry: "Catalog")
let names = ["Catalog", "Host", "IsomerSwiftUICore", "HotBridge", "IsomerSwiftUI",
             "IsomerPortable", "IsomerPortableMapKit", "IsomerCoreTransferable", "IsomerQuickLook",
             "IsomerPhotosUI", "SwiftProtobuf", "IsomerFFI"]
let configs = [ActionGraph.Configuration(id: 1, isTool: false, mnemonic: "darwin_arm64-fastbuild")]
let targets = names.enumerated().map { ActionGraph.Target(id: $0.offset, label: "//probe:" + $0.element) }
let actions = names.enumerated().map { i, name in
    var args = ["-target", "arm64-apple-macos14.0", "-module-name", name]
    switch name {
    case "Catalog":
        args += AppleModuleCheck.imports.sorted().flatMap { ["-module-alias", $0] }
        args += ["-DISOMER_SWIFTUI", "iso_feature_main", "bin/plugin#IsomerSwiftUIMacros"]
    case "IsomerSwiftUICore": args += ["external/isomer+/shared/swift_ui_core/Runtime.swift"]
    case "IsomerFFI": args += ["swift_ffi/swift_ffi/SharedABI.swift"]
    default: break
    }
    return ActionGraph.Action(mnemonic: "SwiftCompile", arguments: args, configurationId: 1, targetId: i)
}
func verify(_ list: [ActionGraph.Action]) throws {
    try check.check(ActionGraph(actions: list, targets: targets, configuration: configs))
}
func reject(_ expected: String, body: () throws -> Void) {
    do { try body(); fatalError("Missed " + expected) }
    catch { precondition(String(describing: error).contains(expected), String(describing: error)) }
}
try verify(actions)
let link = ActionGraph.Action(mnemonic: "ObjcLink", arguments: ["-o", "bazel-out/app_bin", "-o", "bazel-out/app_bin"],
                              configurationId: 1, targetId: 1)
let graph = ActionGraph(actions: actions + [link], targets: targets, configuration: configs)
reject("No Apple compile for IsomerAppleDriver") {
    try check.check(graph, requireDriver: true)
}
let driver = ActionGraph.Action(mnemonic: "SwiftCompile",
    arguments: ["-target", "arm64-apple-macos14.0", "-module-name", "IsomerAppleDriver"],
    configurationId: 1, targetId: targets.count)
let driven = ActionGraph(actions: actions + [driver],
    targets: targets + [.init(id: targets.count, label: "//drive/apple")], configuration: configs)
try check.check(driven, requireDriver: true)
reject("Two producers for SwiftProtobuf") {
    let proto = actions[names.firstIndex(of: "SwiftProtobuf")!]
    let second = ActionGraph.Action(mnemonic: "SwiftCompile", arguments: proto.arguments,
                                    configurationId: 2, targetId: proto.targetId)
    try check.check(ActionGraph(actions: driven.actions + [second], targets: driven.targets,
        configuration: configs + [.init(id: 2, isTool: false, mnemonic: "darwin_arm64-fastbuild-ST-driver")]),
        requireDriver: true)
}
let binary = try graph.linkOutput("//probe:Host")
precondition(binary == "bazel-out/app_bin")
reject("Expected one ObjcLink") { _ = try graph.linkOutput("//probe:Unknown") }
reject("Expected one ObjcLink") {
    _ = try ActionGraph(actions: [link, link], targets: targets, configuration: configs).linkOutput("//probe:Host")
}
reject("Missing aliases") {
    var partial = actions
    let args = actions[0].arguments!.map { $0 == "QuickLook=IsomerQuickLook" ? "Other=OtherImpl" : $0 }
    partial[0] = .init(mnemonic: "SwiftCompile", arguments: args, configurationId: 1, targetId: 0)
    try verify(partial)
}
reject("No Apple compile for IsomerPhotosUI") {
    try verify(actions.filter { $0.targetId != names.firstIndex(of: "IsomerPhotosUI") })
}
reject("Expected one IsomerSwiftUIMacros provider") {
    var doubled = actions
    doubled[0] = .init(mnemonic: "SwiftCompile", arguments: actions[0].arguments! + ["other/plugin#IsomerSwiftUIMacros"], configurationId: 1, targetId: 0)
    try verify(doubled)
}
reject("Two producers") { try verify(actions + [actions.last!]) }
reject("Repeated source") {
    try verify(actions + [.init(mnemonic: "SwiftCompile", arguments: ["-target", "arm64-apple-macos14.0", "-module-name", "OldTree", "shared/swift_ui_core/Runtime.swift"], configurationId: 1, targetId: 2)])
}
reject("Misplaced") {
    try verify(actions + [.init(mnemonic: "SwiftCompile", arguments: ["-target", "arm64-apple-macos14.0", "-module-name", "OldTree", "-DISOMER_SWIFTUI"], configurationId: 1, targetId: 2)])
}
// An adapter outside the SDK list can inherit a single alias even when
// neither the feature flag nor the SwiftUI alias leaks into its compile.
reject("Unexpected aliases") {
    let adapter = ["-target", "arm64-apple-macos14.0", "-module-name", "HostAdapter",
                   "-module-alias", "QuickLook=IsomerQuickLook"]
    try verify(actions + [.init(mnemonic: "SwiftCompile", arguments: adapter, configurationId: 1, targetId: 1)])
}
let symbols = """
_main
_iso_feature_main
_swift_ffi_alloc
_swift_ffi_dealloc
_swift_ffi_string_copy
_swift_ffi_string_len
_swift_ffi_string_release
_swift_ffi_closure_call
_swift_ffi_closure_release
_swift_ffi_async_resume
_iso_hot_set_host
_iso_hot_start
_iso_hot_render
_iso_hot_render_pending
_iso_hot_shutdown
_iso_hot_pending_tasks
_iso_hot_resize
_iso_hot_configure
_iso_hot_set_color_scheme
_iso_hot_set_scene_phase
_iso_hot_set_size_classes
_iso_hot_event
_iso_hot_key_event
"""
try check.checkDefinitions(symbols)
reject("got 2") { try check.checkDefinitions(symbols + "\n_swift_ffi_alloc") }
reject("got 0") { try check.checkDefinitions(symbols.replacingOccurrences(of: "_iso_hot_start", with: "")) }
print("PASS graph and definition checks, thirteen mutations refused")

// With the checker executable as an argument, exercise its file and exit-code
// contract for both the app with a feature and an ordinary native host.
precondition(CommandLine.arguments.count == 2, "Expected the checker runfile")
do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    func run(_ list: [ActionGraph.Action], _ text: String, entry: String, failure: String? = nil) throws {
        let graph = ActionGraph(actions: list, targets: targets, configuration: configs)
        let json = root.appendingPathComponent("graph.json")
        let nm = root.appendingPathComponent("definitions.txt")
        try JSONEncoder().encode(graph).write(to: json)
        try text.write(to: nm, atomically: true, encoding: .utf8)
        let process = Process()
        // Resolve external Bazel rootpaths (../repo/...) before Process launches the tool.
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1]).absoluteURL.standardizedFileURL
        process.arguments = ["Host", entry, json.path, nm.path]
        let diagnostics = Pipe()
        process.standardError = diagnostics
        try process.run()
        let message = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        precondition(process.terminationReason == .exit)
        precondition(process.terminationStatus == (failure == nil ? 0 : 1), message)
        if let failure { precondition(message.contains(failure), message) }
    }
    try run(actions, symbols, entry: "Catalog")
    try run([actions[1]], "_main\n", entry: "-")
    try run([actions[1]], "_main\n_iso_feature_main", entry: "-", failure: "_iso_feature_main")
    try run(actions, symbols + "\n_swift_ffi_alloc", entry: "Catalog", failure: "_swift_ffi_alloc")
    try run(actions + [actions.last!], symbols, entry: "Catalog", failure: "Two producers")
    print("PASS command line for feature and native apps, three mutations refused")
}
