import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CognitiveSubstrateContracts.swift` | `CognitiveSubstrateDependencies`, `CognitiveEmbeddingBatch`: checked reads |

public struct CognitiveSubstrateDependencies: Sendable {
    public var growthProjection: @Sendable (JSONValue) async -> PartFaceSnapshot
    public var now: @Sendable () -> Date
    public var makeUUID: @Sendable () -> UUID
    public var decisions: @Sendable () async -> CognitiveCueRead<[String: Experience]>
    public var remReplacements: @Sendable () async -> CognitiveCueRead<[String: String]>
    public var userName: @Sendable () throws -> String
    public var attentionProjectionSink: @Sendable (CognitiveAttentionSignals?) -> Void
    public var dynamics: @Sendable () throws -> PersonalityDynamicsConfiguration
    public var dreamThemes: @Sendable (_ message: String, _ spent: Set<String>) async -> CognitiveCueRead<[CognitiveDreamTheme]>
    public var embedTexts: @Sendable (_ texts: [String]) async throws -> CognitiveEmbeddingBatch?
    public var passages: @Sendable (_ text: String) async -> [String]
    public var embeddingEpoch: @Sendable () async throws -> String?
    public var embeddingsOff: @Sendable () async -> Bool
    public var trustedPeers: @Sendable (_ peers: [String]) -> Set<String>
    public var carePersonAliases: @Sendable () throws -> [String: String]
    public var surfaceIsPrivate: @Sendable (_ surface: String) -> Bool
    public var sinceGap: @Sendable (_ from: Date, _ to: Date, _ surface: String) async -> CognitiveCueRead<[String]>

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        makeUUID: @escaping @Sendable () -> UUID = { UUID() },
        userName: @escaping @Sendable () throws -> String = { "" },
        attentionProjectionSink: @escaping @Sendable (CognitiveAttentionSignals?) -> Void = { _ in },
        dynamics: @escaping @Sendable () throws -> PersonalityDynamicsConfiguration = { .default },
        dreamThemes: @escaping @Sendable (String, Set<String>) async -> CognitiveCueRead<[CognitiveDreamTheme]>
            = { _, _ in CognitiveCueRead([]) },
        embedTexts: @escaping @Sendable ([String]) async throws -> CognitiveEmbeddingBatch? = { _ in nil },
        passages: @escaping @Sendable (String) async -> [String] = { [$0] },
        embeddingEpoch: @escaping @Sendable () async throws -> String? = { nil },
        embeddingsOff: @escaping @Sendable () async -> Bool = { false },
        trustedPeers: @escaping @Sendable ([String]) -> Set<String> = { _ in [] },
        carePersonAliases: @escaping @Sendable () throws -> [String: String] = { [:] },
        surfaceIsPrivate: @escaping @Sendable (String) -> Bool = { _ in false },
        sinceGap: @escaping @Sendable (Date, Date, String) async -> CognitiveCueRead<[String]>
            = { _, _, _ in CognitiveCueRead([]) },
        decisions: @escaping @Sendable () async -> CognitiveCueRead<[String: Experience]> = { CognitiveCueRead([:],
            unreadable: ["Approval decision reader is not bound"]) },
        remReplacements: @escaping @Sendable () async -> CognitiveCueRead<[String: String]>
            = { CognitiveCueRead([:], unreadable: ["REM proposal reader is not bound"]) },
        growthProjection: @escaping @Sendable (JSONValue) async -> PartFaceSnapshot = { _ in
            .init(part: "growth-week", version: nil, sourceEpoch: 0, status: .unavailable, face: nil,
                error: .init(code: "unavailable", message: "The growth projection is not bound."), owed: false)
        }
    ) {
        self.now = now
        self.makeUUID = makeUUID
        self.decisions = decisions
        self.remReplacements = remReplacements
        self.userName = userName
        self.attentionProjectionSink = attentionProjectionSink
        self.dynamics = dynamics
        self.dreamThemes = dreamThemes
        self.embedTexts = embedTexts
        self.passages = passages
        self.embeddingEpoch = embeddingEpoch
        self.embeddingsOff = embeddingsOff
        self.trustedPeers = trustedPeers
        self.carePersonAliases = carePersonAliases
        self.surfaceIsPrivate = surfaceIsPrivate
        self.sinceGap = sinceGap
        self.growthProjection = growthProjection
    }

    public static let live = CognitiveSubstrateDependencies()
}

public struct CognitiveEmbeddingBatch: Sendable {
    public var epoch: String
    public var vectors: [[Float]]

    public init(epoch: String, vectors: [[Float]]) {
        self.epoch = epoch
        self.vectors = vectors
    }
}

public struct CognitiveCueRead<Value: Sendable>: Sendable {
    public var value: Value
    public var unreadable: [String]

    public init(_ value: Value, unreadable: [String] = []) {
        self.value = value
        self.unreadable = unreadable
    }
}

public enum CognitiveReceiptReadUnavailability: String, Sendable, Equatable {
    case cognitionDisabled = "cognition_disabled"
    case persistenceDisabled = "persistence_disabled"
    case storeUnavailable = "store_unavailable"
    case readFailed = "receipt_read_failed"
}

public enum CognitiveReceiptRead: Sendable, Equatable {
    case available([CognitiveReceiptRecord])
    case unavailable(CognitiveReceiptReadUnavailability)
}
