import Foundation

/// A platform's pictures taken in parts, each by a phone of its own
/// (tools/proof/proof.py's --part): one part's list of them, as its cell's
/// manifest.json has it.
package struct Part {
    package var name: String
    /// Every picture of the whole, in its order.
    package var expected: [String]
    /// Those it took.
    package var captures: [String]

    package init(name: String, expected: [String], captures: [String]) {
        (self.name, self.expected, self.captures) = (name, expected, captures)
    }
}

package struct PartsError: Error, CustomStringConvertible {
    package var description: String
}

/// Which part has each picture of the whole, in the whole's order. Refuses a
/// picture no part has, one that two have, one that isn't the whole's, and
/// parts of different wholes.
package func joined(_ parts: [Part]) throws -> [(capture: String, part: Int)] {
    guard let expected = parts.first?.expected, !expected.isEmpty else { throw PartsError(description: "no pictures to join") }
    for part in parts where part.expected != expected {
        throw PartsError(description: "\(part.name) is a part of other pictures than \(parts[0].name)")
    }
    var found: [String: Int] = [:]
    for (index, part) in parts.enumerated() {
        for capture in part.captures {
            if let other = found.updateValue(index, forKey: capture) {
                throw PartsError(description: "\(capture) is there twice: \(parts[other].name), \(part.name)")
            }
        }
    }
    let unknown = Set(found.keys).subtracting(expected).sorted()
    guard unknown.isEmpty else { throw PartsError(description: "not among the pictures asked for: \(unknown.joined(separator: ", "))") }
    let missing = expected.filter { found[$0] == nil }
    guard missing.isEmpty else { throw PartsError(description: "no part has \(missing.joined(separator: ", "))") }
    return expected.map { ($0, found[$0]!) }
}
