import Foundation
// Blueprint: | `Experience.swift` | Canonical experiences with birth steering stamps, when and by what evidence the user came to know one, and obligation lifecycle contracts |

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
        private enum Status: Codable, Sendable, Equatable {
            case word(String)
            case thought(Thought.Outcome)

            var rawWord: String {
                switch self {
                case .word(let word): word
                case .thought(let outcome): outcome.rawValue
                }
            }

            init(from decoder: any Decoder) throws {
                self = .word(try decoder.singleValueContainer().decode(String.self))
            }

            func encode(to encoder: any Encoder) throws {
                var field = encoder.singleValueContainer()
                try field.encode(rawWord)
            }
        }

        private enum CodingKeys: String, CodingKey { case value = "status", domain, effects, at }

        private var value: Status
        public var domain: String
        public var status: String { value.rawWord }
        public var thought: Thought.Outcome? {
            guard case .thought(let outcome) = value else { return nil }
            return outcome
        }
        public var effects: Effects?
        public var at: String?
        public init(domain: String, status: String, effects: Effects? = nil, at: String? = nil) {
            self.domain = domain
            self.value = .word(status)
            self.effects = effects
            self.at = at
        }

        public init(thought: Thought.Outcome) {
            domain = "attention"
            value = .thought(thought)
            effects = thought.hadEffect ? .occurred : Effects.none
        }

        public func checked(for kind: Kind) throws -> Self {
            if kind != .thought, thought != nil {
                throw DecodingError.dataCorrupted(.init(codingPath: [Experience.CodingKeys.outcome, CodingKeys.value],
                    debugDescription: "a typed thought outcome requires a thought experience"))
            }
            guard kind == .thought, case .word(let word) = value else { return self }
            guard let outcome = Thought.Outcome(rawValue: word) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [Experience.CodingKeys.outcome, CodingKeys.value],
                    debugDescription: "unfamiliar thought outcome \(word.debugDescription)"))
            }
            var checked = self
            checked.value = .thought(outcome)
            return checked
        }
    }

    public struct Face: Codable, Sendable, Equatable {
        public var words: String
        public var artifacts: [Ref]
        public var row: PartFace.Row?
        public var from: String?
        public var subtitle: String?
        public var shown: String?
        public init(words: String, artifacts: [Ref], row: PartFace.Row? = nil, from: String? = nil, subtitle: String? = nil,
                    shown: String? = nil) {
            self.words = words
            self.artifacts = artifacts
            self.row = row
            self.from = from
            self.subtitle = subtitle
            self.shown = shown
        }
    }

    public struct Known: Codable, Sendable, Hashable {
        public enum Evidence: String, Codable, Sendable { case seen, answered, opened, heard }

        public var at: String
        public enum Reach: Int, Codable, Sendable {
            case line = 1, entered, end

            public func advances(_ earlier: Self?) -> Bool { rawValue > (earlier?.rawValue ?? 0) }
        }
        public var by: Evidence
        public var reach: Reach?
        public var onToday: Bool?
        public init(at: String, by: Evidence) {
            self.at = at
            self.by = by
        }
    }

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
    public var sequence: Int64?
    public var progress: String?
    public var known: Known?
    public var cause: [String]
    public var evidence: [Ref]
    public var outcome: Outcome?
    public var face: Face?
    public var attribution: MessageAttribution?
    public var heardAccess: ICloudChatFileAccessPolicy.Ceiling?
    public static func addressSpellings(_ address: String) -> (current: String, earlier: String) {
        switch address {
        case "her", "self": ("self", "her")
        default: (address, address)
        }
    }

    public enum Notice: Codable, Sendable, Equatable {
        case requested, inbox, onReturn(String), immediate(String)
    }

    public var notice: Notice?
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

    private enum CodingKeys: String, CodingKey {
        case id, kind, at, updatedAt, sequence, progress, known, cause, evidence, outcome, face, attribution, heardAccess
        case notice, addressedTo, owes, claims, steeredBy, happening, thought
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        let kind = try fields.decode(Kind.self, forKey: .kind)
        self.kind = kind
        at = try fields.decode(String.self, forKey: .at)
        updatedAt = try fields.decodeIfPresent(String.self, forKey: .updatedAt)
        sequence = try fields.decodeIfPresent(Int64.self, forKey: .sequence)
        progress = try fields.decodeIfPresent(String.self, forKey: .progress)
        known = try fields.decodeIfPresent(Known.self, forKey: .known)
        cause = try fields.decode([String].self, forKey: .cause)
        evidence = try fields.decode([Ref].self, forKey: .evidence)
        outcome = try fields.decodeIfPresent(Outcome.self, forKey: .outcome)?.checked(for: kind)
        face = try fields.decodeIfPresent(Face.self, forKey: .face)
        attribution = try? fields.decodeIfPresent(MessageAttribution.self, forKey: .attribution)
        heardAccess = try fields.decodeIfPresent(ICloudChatFileAccessPolicy.Ceiling.self, forKey: .heardAccess)
        notice = try fields.decodeIfPresent(Notice.self, forKey: .notice)
        addressedTo = try fields.decode([String].self, forKey: .addressedTo)
        owes = try fields.decode([String: Obligation].self, forKey: .owes)
        claims = try fields.decode([Claim].self, forKey: .claims)
        steeredBy = try fields.decodeIfPresent([String].self, forKey: .steeredBy)
        happening = try fields.decodeIfPresent(Happening.self, forKey: .happening)
        thought = try fields.decodeIfPresent(Thought.self, forKey: .thought)
        if thought?.contributingDoors?.contains("") == true {
            throw DecodingError.dataCorruptedError(forKey: .thought, in: fields,
                debugDescription: "A thought's contributing door must have a name.")
        }
    }

    public var isOpen: Bool { owes.values.contains { !$0.phase.isSettled } }

    public static func answer(run: String) -> String { "answer:" + run }

}

public enum ObligationPhase: String, Codable, Sendable, Hashable {
    case owed
    case reserved
    case preDispatchFailed = "pre_dispatch_failed"
    case dispatchStarted = "dispatch_started"
    case accepted
    case rejected
    case outcomeUnknown = "outcome_unknown"
    case letGo = "let_go"

    public enum LetGo: String, Codable, Sendable { case cancelled, failed, expired, abandoned, read, answered, replaced, retired }

    public var isSettled: Bool { self == .accepted || self == .letGo }

    public enum Step: Sendable, Equatable { case already, allowed, refused }

    public func step(to next: ObligationPhase) -> Step {
        if next == self, next != .dispatchStarted { return .already }
        let from: Set<ObligationPhase> = switch next {
        case .owed: []
        case .reserved: [.owed, .preDispatchFailed, .rejected]
        case .dispatchStarted: [.reserved]
        case .accepted: [.owed, .dispatchStarted, .outcomeUnknown, .rejected]
        case .rejected, .outcomeUnknown: [.dispatchStarted]
        case .preDispatchFailed: [.reserved, .preDispatchFailed]
        case .letGo: []
        }
        return from.contains(self) ? .allowed : .refused
    }
}
