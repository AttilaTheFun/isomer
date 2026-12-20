// Run once per Apple destination and architecture, on a single app's
// SwiftCompile aquery JSON and its unstripped, defined-only nm -Uj output.
import Foundation

package struct CheckFailure: Error, CustomStringConvertible {
    package let description: String
    package init(_ message: String) { description = message }
}

package struct ActionGraph: Codable {
    struct Action: Codable {
        let mnemonic: String
        let arguments: [String]?
        let configurationId: Int
        let targetId: Int
    }
    struct Target: Codable {
        let id: Int
        let label: String
    }
    struct Configuration: Codable {
        let id: Int
        let isTool: Bool?
        let mnemonic: String
    }
    let actions: [Action]
    let targets: [Target]
    let configuration: [Configuration]

    package func linkOutput(_ label: String) throws -> String {
        let ids = Set(targets.filter { $0.label == label }.map(\.id))
        let links = actions.filter { ids.contains($0.targetId) && $0.mnemonic == "ObjcLink" }
        guard links.count == 1, let flags = links[0].arguments else {
            throw CheckFailure("Expected one ObjcLink action for \(label), found \(links.count)")
        }
        let outputs = Set(zip(flags, flags.dropFirst()).compactMap { $0 == "-o" ? $1 : nil })
        guard outputs.count == 1, let path = outputs.first, path.hasPrefix("bazel-out/"),
              !path.split(separator: "/").contains("..") else {
            throw CheckFailure("Ambiguous link output for \(label)")
        }
        return path
    }
}

package struct AppleModuleCheck {
    let features: Set<String>
    package let host: String
    let entry: String?
    package init(features: Set<String>, host: String, entry: String?) {
        self.features = features
        self.host = host
        self.entry = entry
    }

    static let imports: Set<String> = [
        "SwiftUI=IsomerSwiftUICore", "CoreTransferable=IsomerCoreTransferable",
        "Isomer=IsomerPortable", "IsomerMapKit=IsomerPortableMapKit",
        "QuickLook=IsomerQuickLook", "PhotosUI=IsomerPhotosUI",
    ]
    let sdk: Set<String> = [
        "IsomerSwiftUICore", "IsomerFFI", "IsomerSwiftUI", "IsomerTreeMessages",
        "IsomerNetworkHost", "IsomerFoundation", "SwiftProtobuf", "IsomerPortable", "IsomerPortableMapKit",
        "IsomerPhotosUI", "IsomerCoreTransferable", "IsomerQuickLook", "HotBridge",
    ]

    package func check(_ graph: ActionGraph, requireDriver: Bool = false) throws {
        let configs = Dictionary(uniqueKeysWithValues: graph.configuration.map { ($0.id, $0) })
        let labels = Dictionary(uniqueKeysWithValues: graph.targets.map { ($0.id, $0.label) })
        var producers: [String: String] = [:]
        var sourceOwners: [String: String] = [:]
        var repeated: [String: String] = [:]
        // Diagnose the duplicated SDK first even if the old feature transition
        // also supplied aliases on the first producer.
        var optionFailure: CheckFailure?
        for action in graph.actions where action.mnemonic == "SwiftCompile" {
            guard let config = configs[action.configurationId], let label = labels[action.targetId],
                  let args = action.arguments else { throw CheckFailure("Incomplete SwiftCompile action") }
            if config.isTool == true || config.mnemonic.contains("-exec") { continue }
            func values(_ option: String) -> [String] {
                zip(args, args.dropFirst()).compactMap { $0 == option ? $1 : nil }
            }
            guard let module = values("-module-name").first else {
                throw CheckFailure("Missing module name for \(label)")
            }
            let owner = "\(label) [\(config.mnemonic) #\(config.id)] as \(module)"
            let triple = values("-target").first ?? ""
            // An iOS host can bundle a separate wasm feature.
            if !triple.contains("-apple-") { continue }
            let flags = Set(values("-D"))
            let featureFlag = flags.contains("ISOMER_SWIFTUI") || args.contains("-DISOMER_SWIFTUI")
            let aliases = values("-module-alias") + args.compactMap {
                $0.hasPrefix("-module-alias=") ? String($0.dropFirst("-module-alias=".count)) : nil
            }
            let renamed = args.contains("iso_feature_main")
            let feature = features.contains(module)
            let coreAlias = aliases.contains("SwiftUI=IsomerSwiftUICore")
            if feature != featureFlag || feature != coreAlias || renamed != (module == entry) {
                optionFailure = optionFailure ?? CheckFailure("Misplaced feature options on \(owner)")
            }
            if feature {
                let missing = Self.imports.subtracting(aliases)
                if !missing.isEmpty {
                    optionFailure = optionFailure ?? CheckFailure("Missing aliases on \(owner): \(missing.sorted())")
                }
                let providers = args.filter { $0.hasSuffix("#IsomerSwiftUIMacros") }
                if providers.count != 1 {
                    optionFailure = optionFailure ?? CheckFailure("Expected one IsomerSwiftUIMacros provider on \(owner), got \(providers.count)")
                }
            }
            // The host and SDK must be alias-free. Also catch individual
            // feature mappings on transitive app dependencies, while allowing
            // third-party packages to resolve unrelated module collisions.
            if !feature && !aliases.isEmpty &&
                (sdk.contains(module) || module == host || !Self.imports.isDisjoint(with: aliases)) {
                optionFailure = optionFailure ?? CheckFailure("Unexpected aliases on \(owner): \(aliases)")
            }
            if requireDriver || sdk.contains(module) || module == host || feature {
                if let other = producers.updateValue(owner, forKey: module) {
                    throw CheckFailure("Two producers for \(module): \(other), \(owner)")
                }
            }
            for arg in args where arg.hasSuffix(".swift") && !arg.hasPrefix("-") {
                let path = "/" + arg
                for directory in ["/shared/swift_ui_core/", "/swift_ffi/swift_ffi/"] {
                    guard let range = path.range(of: directory) else { continue }
                    let source = String(path[range.lowerBound...])
                    if let other = sourceOwners.updateValue(owner, forKey: source), other != owner {
                        repeated[source] = "Repeated source \(source): \(other), \(owner)"
                    }
                }
            }
        }
        let witnesses = ["/swift_ffi/swift_ffi/SharedABI.swift", "/shared/swift_ui_core/Runtime.swift"]
        if !repeated.isEmpty {
            let details = witnesses.compactMap { repeated[$0] }
            throw CheckFailure(details.isEmpty ? repeated.values.sorted()[0] : details.joined(separator: "\n"))
        }
        if let optionFailure { throw optionFailure }
        var required = features.union([host])
        if requireDriver { required.insert("IsomerAppleDriver") }
        if let entry {
            required.formUnion(Self.imports.compactMap { $0.split(separator: "=").last.map(String.init) })
            required.formUnion([entry, "IsomerSwiftUICore", "IsomerSwiftUI", "IsomerTreeMessages",
                                "IsomerFFI", "SwiftProtobuf", "HotBridge"])
            for source in witnesses {
                guard sourceOwners[source] != nil else { throw CheckFailure("Missing source witness \(source)") }
            }
        }
        for module in required.sorted() where producers[module] == nil {
            throw CheckFailure("No Apple compile for \(module)")
        }
    }

    package func checkDefinitions(_ text: String) throws {
        let names = text.split(whereSeparator: \.isNewline).map(String.init)
        let ffi = ["alloc", "dealloc", "string_copy", "string_len", "string_release",
                   "closure_call", "closure_release", "async_resume"].map { "_swift_ffi_" + $0 }
        let bridge = ["set_host", "start", "render", "render_pending", "shutdown", "pending_tasks",
                      "resize", "configure", "set_color_scheme", "set_scene_phase", "set_size_classes",
                      "event", "key_event"].map { "_iso_hot_" + $0 }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        for name in ["_main", "_iso_feature_main"] + bridge + ffi {
            let count = counts[name, default: 0]
            let expected = name == "_main" || entry != nil ? 1 : 0
            if entry == nil && ffi.contains(name) && count <= 1 { continue }
            if count != expected { throw CheckFailure("\(name): expected \(expected) definitions, got \(count)") }
        }
    }
}
