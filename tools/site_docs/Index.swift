// Convert Swift symbol graphs into the searchable reference for one public
// import. Compiler identifiers, source paths and unrelated modules stay out.
import Foundation

struct Graph: Decodable {
    struct Module: Decodable { let name: String }
    struct Symbol: Decodable {
        struct ID: Decodable { let precise: String }
        struct Kind: Decodable { let displayName: String }
        struct Comment: Decodable {
            struct Line: Decodable { let text: String }
            let lines: [Line]
        }
        struct Fragment: Decodable {
            let spelling: String
            let preciseIdentifier: String?
        }
        let identifier: ID
        let kind: Kind
        let pathComponents: [String]
        let declarationFragments: [Fragment]?
        let accessLevel: String?
        let spi: Bool?
        let docComment: Comment?

        var signature: String { declarationFragments?.map(\.spelling).joined() ?? "" }

        var visible: Bool {
            guard accessLevel == "public" || accessLevel == "open" || accessLevel == nil,
                  spi != true, !identifier.precise.contains("::SYNTHESIZED::"),
                  !signature.contains("@_spi"), !pathComponents.isEmpty else { return false }
            return !pathComponents.contains { $0.isEmpty || $0.hasPrefix("_") }
        }

        func declaration(in module: String) -> Reference.Declaration {
            let path = pathComponents.dropFirst(pathComponents.count == 1 ? 0 : 1)
            let name = path.joined(separator: ".")
            return Reference.Declaration(
                name: name, kind: kind.displayName,
                signature: signature.isEmpty ? name : signature,
                documentation: docComment?.lines.map(\.text).joined(separator: "\n"),
                module: module)
        }
    }
    struct Relationship: Decodable { let source, target, kind: String }
    let module: Module
    let symbols: [Symbol]
    let relationships: [Relationship]
}

struct Index {
    let name: String
    let exports: Set<String>
    let support: Set<String>

    func build(_ graphs: [Graph]) -> [Reference] {
        typealias Entry = (symbol: Graph.Symbol, module: String)
        var types: [String: Entry] = [:]
        var roots: [String: [Entry]] = [:]
        var parents: [String: String] = [:]
        var owners: [String: String] = [:]
        var members: [String: [Reference.Declaration]] = [:]
        for graph in graphs {
            let module = graph.module.name
            for edge in graph.relationships {
                switch edge.kind {
                case "inheritsFrom": parents[edge.source] = edge.target
                case "memberOf", "requirementOf", "optionalRequirementOf": owners[edge.source] = edge.target
                default: break
                }
            }
            for symbol in graph.symbols where symbol.visible && symbol.pathComponents.count == 1 {
                let entry = (symbol, module)
                types[symbol.identifier.precise] = entry
                if module == name || exports.contains(module) {
                    roots[symbol.pathComponents[0], default: []].append(entry)
                }
            }
        }
        // Match by identifier, including extensions declared by a different
        // module. For nested declarations walk outward to the top-level type.
        for graph in graphs {
            let origin = graph.module.name
            let visibleName = exports.contains(origin) || support.contains(origin) ? name : origin
            for symbol in graph.symbols where symbol.visible && symbol.pathComponents.count > 1 {
                guard var root = owners[symbol.identifier.precise] else { continue }
                for _ in symbol.pathComponents.dropFirst(2) {
                    guard let next = owners[root] else { break }
                    root = next
                }
                let declaration = symbol.declaration(in: visibleName)
                members[root, default: []].append(declaration)
                // A module may provide extensions only (e.g. platform UI adapters).
                let host = symbol.pathComponents[0]
                if origin == name || exports.contains(origin), roots[host] == nil, types[root] == nil {
                    let placeholder = Graph.Symbol(identifier: .init(precise: root), kind: .init(displayName: "Extension"),
                        pathComponents: [host], declarationFragments: [.init(spelling: "extension " + host, preciseIdentifier: nil)],
                        accessLevel: "public", spi: nil, docComment: nil)
                    roots[host] = [(placeholder, name)]
                }
            }
        }
        return roots.keys.sorted().compactMap { key in
            guard let candidates = roots[key] else { return nil }
            // Prefer the façade over its re-exports. Follow same-name aliases
            // only when the target is actually present in the supplied graphs.
            let ordered = candidates.sorted {
                ($0.module != name ? 1 : 0, $0.symbol.signature) < ($1.module != name ? 1 : 0, $1.symbol.signature)
            }
            guard let primary = ordered.first else { return nil }
            let item = primary.symbol
            let type = (item.declarationFragments ?? []).compactMap { part -> Graph.Symbol? in
                guard part.spelling == key, let id = part.preciseIdentifier, id != item.identifier.precise,
                      let target = types[id], target.symbol.pathComponents == [key] else { return nil }
                return target.symbol
            }.first ?? item
            let id = type.identifier.precise
            let parent = parents[id].flatMap { types[$0]?.symbol.pathComponents.first }
            var entries = members[id] ?? []
            if id != item.identifier.precise { entries += members[item.identifier.precise] ?? [] }
            // A support class may have no public page. Surface its properties
            // on the subclass (e.g. AmbientLight.intensity). Nearest wins.
            if !support.isEmpty {
                var properties = Set(entries.filter { $0.kind == "Instance Property" }.map(\.name))
                var visited: Set<String> = [id]
                var ancestor = parents[id]
                while let next = ancestor, visited.insert(next).inserted,
                      let base = types[next], support.contains(base.module),
                      roots[base.symbol.pathComponents[0]] == nil {
                    for var property in members[next] ?? [] where property.kind == "Instance Property" {
                        guard property.owner.isEmpty, properties.insert(property.name).inserted else { continue }
                        property.inheritedFrom = base.symbol.pathComponents.first
                        entries.append(property)
                    }
                    ancestor = parents[next]
                }
            }
            // Retain top-level overloads as declarations, as well as member overloads.
            entries += ordered.dropFirst().filter { $0.module == primary.module }.map { $0.symbol.declaration(in: name) }
            entries.sort { ($0.kind, $0.name, $0.signature, $0.module) < ($1.kind, $1.name, $1.signature, $1.module) }
            var seen = Set<String>()
            return Reference(name: key, parent: parent, definition: type.declaration(in: name),
                             members: entries.filter { seen.insert($0.owner + "\u{0}" + $0.signature).inserted })
        }
    }
}
