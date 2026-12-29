import Foundation
import NativeAgentShared
import PersistenceCore
import MindCore
// Blueprint: | `DreamPendingWork.swift` | Journal checkpoints for diary publication, dream effects and what became of each lesson: the memory it lives in, and what it was to replace and did not |

struct DreamPendingWork: Codable, Sendable {
    static let identityPrefix = "<!-- dream-id "
    static let lessonReceiptKind = "dream.lessons"
    static let lessonReceiptIDKey = "receiptId"
    static let completionStep = "dreamCompleted"
    static let completionDisabledReason = "body disabled"
    private static let publicationStep = "publication"
    let id: UUID
    var mindEpoch: UInt64?
    let date: String
    let trigger: DreamTrigger
    let force: Bool
    let sessionsProcessed: Int
    var sourcePeerIds: [String]?
    var lessons: [DreamLesson]
    var goals: [QuietGoals.Answer]?
    var lessonReceipt: LessonReceipt?
    var reflection: [String: CognitiveReflectionCause]?
    var care: CognitiveCareNight?
    var affect: Double?
    var studioEntries: [String]
    var publication: Publication?
    var reflectionReceipt: CognitiveReflectionReceipt?
    var reflectionAcknowledgment: UUID?
    var completion: Completion?
    var completedSteps: [String: String]?
    var notes: [String: String]?
    var night: UUID?
    var weight: Double?
    var presented: [String]?

    struct Completion: Codable, Sendable {
        let occurredAt: Date
        let feltSummary: String?
        let droppedOptionalItems: Int?
    }

    struct LessonReceipt: Codable, Sendable {
        let id: UUID
        let offered: Int
        var saved = 0
        var savedMemoryIds: [String]?
        var outcomes: [LessonOutcome]?
    }

    struct LessonOutcome: Codable, Sendable {
        enum State: String, Codable, Sendable { case pending, admitted, folded, archived, refused }
        let lesson: String
        let state: State
        var memoryId: String?
        var unresolved: [String] = []
        var reason: String?
    }

    func lessonKey(_ lesson: DreamLesson) -> String {
        id.uuidString + ":" + SHA256Hex.of(utf8: ([lesson.kind, lesson.from, lesson.lesson] + (lesson.replaces ?? [])).joined(separator: "\u{1f}"))
    }

    mutating func finishLesson(at index: Int, outcome: LessonOutcome, epoch: UInt64) {
        let savedID = [.admitted, .folded].contains(outcome.state) ? outcome.memoryId : nil
        if mindEpoch == nil { mindEpoch = epoch }
        var receipt = lessonReceipt ?? LessonReceipt(id: UUID(), offered: lessons.count, savedMemoryIds: [])
        if let savedID {
            receipt.saved += 1
            receipt.savedMemoryIds?.append(savedID)
        }
        receipt.outcomes = (receipt.outcomes ?? []) + [outcome]
        lessonReceipt = receipt
        lessons.remove(at: index)
        if lessons.isEmpty { finish("lessons") }
    }

    func checkLessonReceipt() throws {
        guard let receipt = lessonReceipt else { return }
        guard mindEpoch != nil else { throw PersistenceCoreError.ioFailure("retained dream lesson receipt has no mind epoch") }
        if let ids = receipt.savedMemoryIds, ids.count != receipt.saved || ids.contains(where: { $0.isEmpty }) {
            throw PersistenceCoreError.ioFailure("retained dream lesson identities differ from saved lessons")
        }
        guard receipt.offered > 0, receipt.offered >= lessons.count,
              receipt.saved >= 0, receipt.saved <= receipt.offered - lessons.count else {
            throw PersistenceCoreError.ioFailure("retained dream lesson receipt counts differ from lesson progress")
        }
    }

    var lessonReceiptPayload: JSONValue? {
        guard lessons.isEmpty, let receipt = lessonReceipt else { return nil }
        var fields: [String: JSONValue] = [
            "date": .string(date), "dreamId": .string(id.uuidString), Self.lessonReceiptIDKey: .string(receipt.id.uuidString),
            "offered": .int(Int64(receipt.offered)), "saved": .int(Int64(receipt.saved)), "failed": .int(Int64(receipt.offered - receipt.saved))
        ]
        if let ids = receipt.savedMemoryIds { fields["savedMemoryIds"] = .array(ids.map(JSONValue.string)) }
        if let outcomes = receipt.outcomes {
            fields["outcomes"] = .array(outcomes.map { outcome in
                var row: [String: JSONValue] = ["lesson": .string(outcome.lesson), "state": .string(outcome.state.rawValue)]
                if let id = outcome.memoryId { row["memoryId"] = .string(id) }
                if let reason = outcome.reason { row["reason"] = .string(reason) }
                if !outcome.unresolved.isEmpty { row["notReplaced"] = .array(outcome.unresolved.map(JSONValue.string)) }
                return .object(row)
            })
        }
        return .object(fields)
    }

    mutating func acknowledgeLessonReceipt() {
        lessonReceipt = nil
        finish(Self.lessonReceiptKind)
    }

    mutating func finish(_ step: String, result: String = "done") {
        if step == Self.completionStep { completion = nil }
        if completedSteps == nil { completedSteps = [:] }
        completedSteps?[step] = result
        notes?[step] = nil
    }

    mutating func note(_ step: String, error: Error) {
        if notes == nil { notes = [:] }
        notes?[step] = String(describing: error)
    }

    struct Publication: Codable, Sendable {
        let entry: Data
        let previousDiary: Data?
        let consumedThrough: Date
        var materialThrough: Date? = nil
        var memoriesThrough: Int64? = nil
        var exchangesSince: Double?
        var exchanges: [String: String]?
        var dreamt: DreamReport.Dreamt? = nil
    }

    mutating func finishPublication() {
        publication = nil
        finish(Self.publicationStep)
    }

    var pendingCompletion: Completion? {
        completedSteps?[Self.completionStep] == nil ? completion : nil
    }

    var isSettled: Bool {
        publication == nil && lessons.isEmpty && goals?.isEmpty != false && reflection == nil && reflectionReceipt == nil && reflectionAcknowledgment == nil
            && lessonReceipt == nil && care == nil && affect == nil && studioEntries.isEmpty
            && pendingCompletion == nil
    }

    mutating func discardAfterClear() {
        publication = nil
        lessons = []
        goals = nil
        lessonReceipt = nil
        reflection = nil
        reflectionReceipt = nil
        reflectionAcknowledgment = nil
        care = nil
        affect = nil
        studioEntries = []
        if pendingCompletion != nil {
            finish(Self.completionStep, result: "skipped: mind cleared")
        }
        completion = nil
        notes = nil
        finish("clear", result: "discarded")
    }

    var identityMarker: String { Self.identityPrefix + id.uuidString + " -->" }

    static func directory(_ root: URL) -> URL {
        root.appendingPathComponent("dream_diary/work", isDirectory: true)
    }

    mutating func compact() -> Bool {
        let steps = completedSteps?.filter { !$0.key.hasPrefix("lesson:[") }
        var changed = steps != completedSteps || (completion != nil && pendingCompletion == nil)
        completedSteps = steps
        completion = pendingCompletion
        if isSettled {
            changed = changed || notes != nil || sourcePeerIds != nil || goals != nil
            notes = nil
            sourcePeerIds = nil
            goals = nil
        }
        return changed
    }

    mutating func save(in root: URL) throws {
        _ = compact()
        let directory = Self.directory(root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try DurableFiles.writeDataAtomicDurable(encoder.encode(self),
            to: directory.appendingPathComponent(id.uuidString + ".json"))
    }
}
