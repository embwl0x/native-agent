import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+ConversationalAppraisal.swift` | `CognitiveSubstrate`: what a read message did to the feeling, whose words they were, the words that name what a text is about, and completions |

extension CognitiveSubstrate {
    static func isUserAuthored(_ kind: CognitiveEventKind) -> Bool {
        kind == .userMessageReceived || kind == .userCorrection
    }

    public struct AffectAppraisal: Sendable, Codable {
        public struct BeliefReaction: Sendable, Codable {
            public enum Kind: String, Sendable, Codable { case pushback, confirmed }
            public var kind: Kind
            public var statement: String
            public var evidence: String
        }
        public struct Feeling: Sendable, Codable {
            let name: CognitiveAffectState.NamedFeeling.Name
            var strength: Double
            public let quote: String
        }
        public init() {}
        enum CodingKeys: String, CodingKey {
            case valence, warmth, tension, pressure, arousal, affection, warmthBoost, beliefReaction, chosenRegister, feeling
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            func delta(_ key: CodingKeys, low: Double = -0.65, high: Double = 0.65) throws -> Double {
                let value = try values.decode(Double.self, forKey: key)
                guard value.isFinite, (low...high).contains(value) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "affect delta out of bounds")
                }
                return value
            }
            valence = try delta(.valence)
            warmth = try delta(.warmth)
            tension = try delta(.tension)
            pressure = try delta(.pressure)
            arousal = try delta(.arousal)
            affection = try values.decode(Bool.self, forKey: .affection)
            warmthBoost = try delta(.warmthBoost, low: 0, high: 0.18)
            beliefReaction = try values.decodeIfPresent(BeliefReaction.self, forKey: .beliefReaction)
            chosenRegister = try values.decodeIfPresent(CognitiveRegisterChoice.self, forKey: .chosenRegister)
            if let feeling = try? values.decodeIfPresent(Feeling.self, forKey: .feeling),
               (0...0.65).contains(feeling.strength),
               !feeling.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.feeling = feeling
            }
            if valence < 0 { affection = false }
        }
        var valence = 0.0
        var warmth = 0.0
        var tension = 0.0
        var pressure = 0.0
        var arousal = 0.0
        var affection = false
        var warmthBoost = 0.0
        var affectionWeight = 1.0
        public var beliefReaction: BeliefReaction?
        public var chosenRegister: CognitiveRegisterChoice?
        public var feeling: Feeling?
        var isActive: Bool { valence != 0 || warmth != 0 || tension != 0 || pressure != 0 || arousal != 0 }
    }

    static let landingReactionScale = 0.24
    static func landingScore(fromReactionValence valence: Double) -> Double {
        (valence / landingReactionScale).clampedSigned()
    }
}

extension CognitiveSubstrate {
    static let associationTermLimit = 6
    static let associationMinimumTermLength = 5
    static let associationEndingLength = 3

    static func associationTerms(in text: String) -> [String] {
        let candidates = Set(RecallLexicalNormalization.tellingWords(text)).sorted {
            $0.count != $1.count ? $0.count > $1.count : $0 < $1
        }
        return Array(candidates.prefix(associationTermLimit))
    }
}

extension CognitiveSubstrate {

    enum RelationalSource: Equatable {
        case user
        case peer(String)
        case unknown
        case selfOrMachine

        var appraisalWeight: Double {
            switch self {
            case .user: return 1.0
            case .peer: return CognitiveSubstrate.peerAppraisalWeight
            case .unknown, .selfOrMachine: return 0
            }
        }

        var subjectLabel: String? {
            if case .peer(let agent) = self { return agent }
            return nil
        }
    }

    static let peerAppraisalWeight = 0.5
    static let peerSubjectCharacterCap = 24

    static func relationalSource(for event: CognitiveEvent) -> RelationalSource {
        guard isUserAuthored(event.kind) else { return .selfOrMachine }
        if let author = MessageAttribution.recorded(in: event.metadata) {
            switch author.speaker {
            case .owner: return .user
            case .myself, .body: return .selfOrMachine
            case .unknown: return .unknown
            case .person, .helper, .peer: return .peer(CognitiveCareProvenance.personKey(author.speakerKey))
            }
        }
        guard event.sourceClass == .imported else { return .user }
        guard case .object(let origin)? = event.metadata["origin"],
              case .string(let rawAuthored)? = origin["authored"] else { return .unknown }
        let authored = rawAuthored.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if authored == "human" { return .user }
        guard authored == peerAuthoredAttestation,
              let identity = peerIdentity(metadata: event.metadata), identity != "agent" else { return .unknown }
        let name = identity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !name.isEmpty else { return .unknown }
        return .peer(String(name.prefix(peerSubjectCharacterCap)))
    }

    static let peerAuthoredAttestation = "agent"

    public struct OpenCompletionRead: Sendable, Equatable {
        public let openedAt: Date
        public let expiresAt: Date
        public let careID: UUID?
        package let sessionID: String?
    }

    public func openCompletion(at now: Date) -> OpenCompletionRead? {
        guard let pending = pendingCompletion else { return nil }
        let age = now.timeIntervalSince(pending.recordedAt)
        guard age >= 0, age <= Self.pendingCompletionMaxAge else { return nil }
        return OpenCompletionRead(
            openedAt: pending.recordedAt,
            expiresAt: pending.recordedAt.addingTimeInterval(Self.pendingCompletionMaxAge),
            careID: pending.careID,
            sessionID: pending.sessionId
        )
    }
}
