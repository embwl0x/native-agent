import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `DreamCycleContracts.swift` | Dream reports, source ports, effect requests and receipts |

/// Retain the trigger so dream provenance cannot be guessed from time; scheduled runs use the Mac's local clock.
public enum DreamTrigger: String, Sendable, Equatable, CaseIterable, Codable {
    case schedule
    case manual
}

public struct DreamReport: Sendable, Equatable {
    public var moreMessagesRemain: Bool = false
    public var repair: JSONValue?
    public var sessionsProcessed: Int
    public var entriesWritten: Int
    public var errors: [String]
    public var busy: [String] = []
    public var disabled: Bool
    public var trigger: DreamTrigger
    /// Keep nonfailure skips distinct and name their actual reason; an existing diary entry alone cannot justify skipping new material.
    public var skipReason: String?
    public var careNight: CognitiveCareNight?
    public var preview: JSONValue?
    public var effectsSettled: Int = 0
    var droppedOptionalItems: Int = 0
    public var lessonsSaved: Int = 0

    public var committed: Bool { entriesWritten > 0 && !disabled && errors.isEmpty }
    var stopped: Bool { !errors.isEmpty && errors.allSatisfy { $0 == DreamCycleRunner.stopPendingWords } }

    public init(
        sessionsProcessed: Int = 0,
        entriesWritten: Int = 0,
        errors: [String] = [],
        disabled: Bool = false,
        trigger: DreamTrigger = .schedule,
        skipReason: String? = nil
    ) {
        self.sessionsProcessed = sessionsProcessed
        self.entriesWritten = entriesWritten
        self.errors = errors
        self.disabled = disabled
        self.trigger = trigger
        self.skipReason = skipReason
    }
}

public typealias DreamMemoryDeltaProvider = @Sendable (_ since: Date) async throws -> [String]

public typealias DreamSurpriseProvider = @Sendable (_ since: Date, _ through: Date) async throws -> String

/// Omit felt tone when affect is absent or disabled; feeling-silence stays silence.
/// Use bounded substrate evidence to color tone without scripting dream content.
public typealias DreamFeltSummaryProvider = @Sendable () async throws -> String?

public typealias DreamFeltOriginProvider = @Sendable () async throws -> [CognitiveFeltOrigin]

public typealias DreamCareNightProvider = @Sendable () async throws -> CognitiveCareNight?

/// Send receipts to the injected owner because cognition sits above DreamREMCycle.
/// An unavailable sink must fail explicitly rather than acknowledge.
public typealias DreamReceiptSink = @Sendable (_ kind: String, _ payload: JSONValue) async throws -> Void

/// Acknowledge dream affect only after dated persistence or an explicitly disabled owner.
public typealias DreamDatedMoodSink = @Sendable (
    _ affect: Double,
    _ dateKey: String,
    _ dreamId: UUID,
    _ mindEpoch: UInt64
) async throws -> DreamEffectResult

/// Save produced reflection judgment before integration so no effect can precede its durable cause.
public enum DreamEffect: Sendable {
    case reflectionJudgment([String: CognitiveReflectionCause])
    case reflectionIntegration(CognitiveReflectionReceipt)
    case reflectionAcknowledgment(UUID)
    case care(CognitiveCareNight)
    case completion(occurredAt: Date, feltSummary: String?, droppedOptionalItems: Int?)
}

public struct DreamBusy: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let words: String
    public init(_ words: String) { self.words = words }
    public var errorDescription: String? { words }
    public var description: String { words }
}

public enum DreamEffectResult: Sendable {
    case done
    case skipped(String)
    case reflection(CognitiveReflectionReceipt)
}

public struct DreamDelivery: Sendable {
    public let id: UUID
    public let mindEpoch: UInt64
    public let date: String
    public let trigger: DreamTrigger
    public let force: Bool
    public let sessionsProcessed: Int
    public let effect: DreamEffect
}

public typealias DreamEffectSink = @Sendable (DreamDelivery) async throws -> DreamEffectResult
