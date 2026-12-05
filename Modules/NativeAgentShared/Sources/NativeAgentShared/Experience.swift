import Foundation
// Blueprint: | `Experience.swift` | Canonical experiences with birth steering stamps and obligation lifecycle contracts |

public struct Experience: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case heard, answer, act, decision, run, message, happening, thought
    }

    public struct Ref: Codable, Sendable, Hashable {
        public var source: String
        public var id: String
        public init(source: String, id: String) {
            self.source = source
            self.id = id
        }
    }

    public enum Effects: String, Codable, Sendable {
        case none, occurred, unknown
    }

    public struct Outcome: Codable, Sendable, Equatable {
        public var domain: String
        public var status: String
        public var effects: Effects?
        public var at: String?
        public init(domain: String, status: String, effects: Effects? = nil, at: String? = nil) {
            self.domain = domain
            self.status = status
            self.effects = effects
            self.at = at
        }
    }

    public struct Face: Codable, Sendable, Equatable {
        public var words: String
        public var artifacts: [Ref]
        public var row: PartFace.Row?
        public var from: String?
        public var subtitle: String?
        public init(words: String, artifacts: [Ref], row: PartFace.Row? = nil, from: String? = nil, subtitle: String? = nil) {
            self.words = words
            self.artifacts = artifacts
            self.row = row
            self.from = from
            self.subtitle = subtitle
        }
    }

    /// Owed to one destination until that destination durably accepts it, or its owner lets it go. Settling one obligation never closes another.
    public struct Obligation: Codable, Sendable, Equatable {
        public var to: String
        public var phase: ObligationPhase
        public var attempt: String?
        public var evidence: Ref?
        public var reason: ObligationPhase.LetGo?
        public init(to: String) {
            self.to = to
            self.phase = .owed
        }
    }

    public struct Claim: Codable, Sendable, Hashable {
        public var claim: String
        public var evidence: [Ref]
        public init(claim: String, evidence: [Ref]) {
            self.claim = claim
            self.evidence = evidence
        }
    }

    public var id: String
    public var kind: Kind
    public var at = ""
    public var updatedAt: String?
    /// The last committed event sequence, projected by the store; zero identifies a birth with no appended events.
    public var sequence: Int64?
    public var progress: String?
    public var cause: [String]
    public var evidence: [Ref]
    public var outcome: Outcome?
    public var face: Face?
    public static func addressSpellings(_ address: String) -> (current: String, earlier: String) {
        switch address {
        case "her", "self": ("self", "her")
        default: (address, address)
        }
    }

    public var addressedTo: [String]
    public mutating func normalizeAddresses() {
        addressedTo = addressedTo.map { Self.addressSpellings($0).current }
    }
    public var owes: [String: Obligation]
    public var claims: [Claim]
    public var steeredBy: [String]?
    public var happening: Happening?
    public var thought: Thought?

    public init(id: String, kind: Kind, cause: [String] = [], evidence: [Ref] = [], outcome: Outcome? = nil,
                face: Face? = nil, addressedTo: [String] = [], owes: [String: Obligation] = [:], claims: [Claim] = [],
                happening: Happening? = nil, thought: Thought? = nil, steeredBy: [String]? = nil) {
        self.id = id
        self.kind = kind
        self.cause = cause
        self.evidence = evidence
        self.outcome = outcome
        self.face = face
        self.addressedTo = addressedTo
        self.owes = owes
        self.claims = claims
        self.happening = happening
        self.thought = thought
        self.steeredBy = steeredBy
    }

    public var isOpen: Bool { owes.values.contains { !$0.phase.isSettled } }

    /// A run's answer, named by the run so every door that delivers it can settle it without a lookup, and its birth is the same whoever writes it.
    public static func answer(run: String) -> String { "answer:" + run }

}

/// Each destination settles independently. Only its owner may let an obligation go, with a reason; terminal settlements never move again.
public enum ObligationPhase: String, Codable, Sendable, Hashable {
    case owed
    case reserved
    case preDispatchFailed = "pre_dispatch_failed"
    case dispatchStarted = "dispatch_started"
    case accepted
    case rejected
    case outcomeUnknown = "outcome_unknown"
    case letGo = "let_go"

    public enum LetGo: String, Codable, Sendable { case cancelled, failed, expired, abandoned }

    public var isSettled: Bool { self == .accepted || self == .letGo }

    public enum Step: Sendable, Equatable { case already, allowed, refused }

    /// A repeated phase is a no-op, except a second dispatch start. Acceptance with no transport between (the destination wrote it itself) settles
    /// straight from `owed`; a reservation starts from `owed` or a failed preflight.
    public func step(to next: ObligationPhase) -> Step {
        if next == self, next != .dispatchStarted { return .already }
        let from: Set<ObligationPhase> = switch next {
        case .owed: []
        // A refused door may be tried again under a new attempt; an unknown one never is (it may have arrived).
        case .reserved: [.owed, .preDispatchFailed, .rejected]
        case .dispatchStarted: [.reserved]
        // A destination's own receipt is the truth whenever it lands, after an unknown or a refused attempt too.
        case .accepted: [.owed, .dispatchStarted, .outcomeUnknown, .rejected]
        case .rejected, .outcomeUnknown: [.dispatchStarted]
        case .preDispatchFailed: [.reserved, .preDispatchFailed]
        // Only the owner's let-go reaches it, never a step a transport takes.
        case .letGo: []
        }
        return from.contains(self) ? .allowed : .refused
    }
}
