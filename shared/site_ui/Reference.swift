// Shared between the build-time symbol graph reader and the documentation browser.
struct Reference: Codable {
    let name: String
    let parent: String?
    let definition: Declaration
    let members: [Declaration]

    // The graph keeps nested paths (Case.lowercase, LineStyle.Pattern.dash).
    // A type's direct members come first. Each nested type gets its own
    // section, so equally named cases in different enums stay distinct.
    struct Section {
        let name: String
        let members: [Declaration]

        var kinds: [String] {
            func rank(_ kind: String) -> Int {
                if kind == "Initializer" { return 0 }
                if kind.contains("Property") { return 1 }
                if kind.contains("Method") { return 2 }
                return 3
            }
            return Array(Set(members.map(\.kind))).sorted { (rank($0), $0) < (rank($1), $1) }
        }
    }

    var sections: [Section] {
        let groups = Dictionary(grouping: members, by: \.owner)
        return groups.keys.sorted().map { Section(name: $0, members: groups[$0]!) }
    }

    struct Declaration: Codable {
        let name: String
        let kind: String
        let signature: String
        let documentation: String?
        let module: String
        var inheritedFrom: String?

        var owner: String {
            // Parse the path, leaving argument labels and operator names intact.
            let path = baseName
            guard let dot = path.lastIndex(of: "."), dot != path.startIndex,
                  path[path.index(before: dot)] != "." else { return "" }
            return String(path[..<dot])
        }

        var baseName: String { String(name.prefix { $0 != "(" }) }
    }
}
