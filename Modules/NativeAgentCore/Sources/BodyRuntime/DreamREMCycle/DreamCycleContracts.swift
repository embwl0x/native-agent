import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `DreamCycleContracts.swift` | Dream reports (with the dreams written, each told in one line its happening carries), source ports, effect requests and receipts |

public enum DreamTrigger: String, Sendable, Equatable, CaseIterable, Codable {
    case schedule
    case manual
}

public struct DreamReport: Sendable, Equatable {
    public var moreMessagesRemain: Bool = false
    public var repair: JSONValue?
    public var sessionsProcessed: Int
    var sections: [DreamDiary.Section] = []
    public var entriesWritten: Int { sections.filter(\.written).count }
    var advanced = false
    public var errors: [String]
    public var busy: [String] = []
    public var disabled: Bool
    public var trigger: DreamTrigger
    public var skipReason: String?
    public var careNight: CognitiveCareNight?
    public var preview: JSONValue?
    public var effectsSettled: Int = 0
    var droppedOptionalItems: Int = 0
    public var lessonsSaved: Int = 0
    public var dreamt: [Dreamt] { sections.compactMap(\.dreamt) }
    public var nightTotal: Int?
    public var nightCovered: Int?

    public struct Dreamt: Sendable, Equatable, Codable {
        public let title: String
        public let summary: String
        public let mood: String

        public var line: String {
            (title.isEmpty ? "" : "\"" + title + "\": ") + summary + (mood.isEmpty ? "" : " (it felt " + mood.lowercased() + ")")
        }
    }

    public var committed: Bool { entriesWritten > 0 }
    var stopped: Bool { !errors.isEmpty && errors.allSatisfy { $0 == DreamCycleRunner.stopPendingWords } }

    public init(
        sessionsProcessed: Int = 0,
        errors: [String] = [],
        disabled: Bool = false,
        trigger: DreamTrigger = .schedule,
        skipReason: String? = nil
    ) {
        self.sessionsProcessed = sessionsProcessed
        self.errors = errors
        self.disabled = disabled
        self.trigger = trigger
        self.skipReason = skipReason
    }
}

public typealias DreamMemoryDeltaProvider = @Sendable (_ after: Int64) async throws -> DreamMemoryReading

public typealias DreamSurpriseProvider = @Sendable (_ since: Date, _ through: Date) async throws
    -> (surprises: String, meetings: String)

public typealias DreamFeltSummaryProvider = @Sendable () async throws -> (text: String, studioEntryIDs: [String])?

public typealias DreamCareNightProvider = @Sendable (_ replacingSelfReading: Bool, _ presented: Set<String>) async throws -> CognitiveCareNight?

public typealias DreamReceiptSink = @Sendable (_ kind: String, _ payload: JSONValue, _ mindEpoch: UInt64) async throws -> Void

public typealias DreamDatedMoodSink = @Sendable (
    _ affect: Double,
    _ dateKey: String,
    _ dreamId: UUID,
    _ weight: Double,
    _ mindEpoch: UInt64
) async throws -> DreamEffectResult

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
    public let night: UUID
    public let weight: Double
    public let unfinished: Set<UUID>
    public let effect: DreamEffect
}

public struct DreamNightShare: Sendable {
    let messages = DreamCycleRunner.NightMessages()
    public let id: UUID
    public var total: Int?
    public var covered: Int

    public init(id: UUID, total: Int? = nil, covered: Int = 0) {
        self.id = id
        self.total = total
        self.covered = covered
    }
}

public typealias DreamEffectSink = @Sendable (DreamDelivery) async throws -> DreamEffectResult
