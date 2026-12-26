// Shared between the build-time symbol graph reader and the documentation browser.
struct Reference: Codable {
    let name: String
    let parent: String?
    let definition: Declaration
    let members: [Declaration]

    struct Declaration: Codable {
        let name: String
        let kind: String
        let signature: String
        let documentation: String?
        let module: String

        var baseName: String { String(name.prefix { $0 != "(" }) }
    }
}
