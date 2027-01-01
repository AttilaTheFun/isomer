/// One command of a run, in a lane. A lane's steps run one after another, in
/// the plan's order; the lanes run side by side.
public struct Step: Codable, Sendable {
    /// What it is called in the log, and by `after`.
    public var name: String
    public var lane: String
    /// Steps of other lanes this one waits for, by name.
    public var after: [String]
    /// A bash command, run in `directory`, over at its first failure (-e).
    public var command: String
    public var directory: String
    public var environment: [String: String]
    /// What it takes of the environment that the other steps don't see
    /// (`Environment.isSecret`), by name.
    public var needs: [String]
    /// It fails once it has run this long.
    public var minutes: Int

    public init(
        _ name: String, lane: String, after: [String] = [], in directory: String, minutes: Int,
        environment: [String: String] = [:], needs: [String] = [], _ command: String
    ) {
        self.name = name
        self.lane = lane
        self.after = after
        self.directory = directory
        self.minutes = minutes
        self.environment = environment
        self.needs = needs
        self.command = command
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            try values.decode(String.self, forKey: .name), lane: try values.decode(String.self, forKey: .lane),
            after: try values.decodeIfPresent([String].self, forKey: .after) ?? [],
            in: try values.decode(String.self, forKey: .directory), minutes: try values.decode(Int.self, forKey: .minutes),
            environment: try values.decodeIfPresent([String: String].self, forKey: .environment) ?? [:],
            needs: try values.decodeIfPresent([String].self, forKey: .needs) ?? [], try values.decode(String.self, forKey: .command))
    }
}

public struct PlanError: Error, CustomStringConvertible {
    public var description: String
}

/// The steps of a run, in an order in which each can come to its turn.
public struct Plan: Sendable {
    public let steps: [Step]

    /// Refuses an empty plan, two steps of one name, one that waits for a step
    /// that isn't there, and steps that wait for each other.
    public init(_ steps: [Step]) throws {
        guard !steps.isEmpty else { throw PlanError(description: "no steps") }
        var names = Set<String>()
        for step in steps where !names.insert(step.name).inserted {
            throw PlanError(description: "two steps are named \"\(step.name)\"")
        }
        for step in steps {
            for other in step.after where !names.contains(other) {
                throw PlanError(description: "\"\(step.name)\" waits for \"\(other)\", which isn't in the plan")
            }
        }
        self.steps = steps
        var ended = Set<String>()
        while ended.count < steps.count {
            let next = steps.filter { !ended.contains($0.name) && waits(of: $0).isSubset(of: ended) }
            guard !next.isEmpty else {
                let stuck = steps.map(\.name).filter { !ended.contains($0) }
                throw PlanError(description: "these steps wait for each other: \(stuck.joined(separator: ", "))")
            }
            ended.formUnion(next.map(\.name))
        }
    }

    /// What a step waits for: the one before it in its lane, and `after`.
    public func waits(of step: Step) -> Set<String> {
        var names = Set(step.after)
        if let before = steps.prefix(while: { $0.name != step.name }).last(where: { $0.lane == step.lane }) {
            names.insert(before.name)
        }
        return names
    }
}

/// How a step ended.
public enum Ending: Equatable, Sendable {
    case passed
    /// Its exit status; 128 and more, a signal's.
    case failed(Int32)
    /// Longer than its minutes.
    case tooLong
    /// Ended by this tool, whatever it returned.
    case stopped
    case neverStarted
}

public struct Report: Sendable {
    public struct Line: Sendable {
        public var step: Step
        public var ending: Ending
        /// When it began, in seconds after the run did: nil if it never did.
        public var began: Int? = nil
        public var seconds: Int
        public var log: String
    }

    public var lines: [Line]
    /// What ended the run: the first step that failed, or why nothing ran.
    public var failure: String?
    /// Processes of its own that it couldn't end.
    public var left: [Int32]
    /// The most memory the container used, of how much, and when.
    public var memory: String

    /// Every step there is ran to its own end and returned 0.
    public var passed: Bool {
        failure == nil && left.isEmpty && !lines.isEmpty && lines.allSatisfy { $0.ending == .passed }
    }
}

public enum Environment {
    /// What no step sees unless it names it (`Step.needs`): the job's grant,
    /// what its ID token is asked with, GitHub's tokens and any like them.
    public static func isSecret(_ name: String) -> Bool {
        ["NIMBUS_GRANT", "NIMBUS_KEYS", "ACTIONS_ID_TOKEN_REQUEST_URL"].contains(name)
            || ["TOKEN", "GRANT", "SECRET", "PASSWORD", "API_KEY", "PRIVATE_KEY"].contains { name.hasSuffix($0) }
    }

    static func of(_ step: Step, from own: [String: String]) throws -> [String: String] {
        for name in step.needs where own[name]?.isEmpty ?? true {
            throw PlanError(description: "\"\(step.name)\" needs \(name), which isn't set")
        }
        return own.filter { !isSecret($0.key) || step.needs.contains($0.key) }
            .merging(step.environment) { $1 }
    }
}
