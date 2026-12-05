import Foundation
import PersistenceCore
import MindCore
// Blueprint: | `DreamPendingWork.swift` | Encode durable pending work and advance its journal checkpoints |

/// Write progress before diary publication or effects; checkpoints cannot rewrite immutable diary evidence.
struct DreamPendingWork: Codable, Sendable {
    static let identityPrefix = "<!-- dream-id "
    let id: UUID
    let mindEpoch: UInt64?
    let date: String
    let trigger: DreamTrigger
    let force: Bool
    let sessionsProcessed: Int
    let sourcePeerIds: [String]?
    var lessons: [DreamLesson]
    var reflection: [String: CognitiveReflectionCause]?
    var care: Care?
    var affect: Double?
    var studioEntries: [String]
    /// Retain exact diary write and cutoff until both land to close the two-file crash window.
    var publication: Publication?
    var reflectionReceipt: CognitiveReflectionReceipt?
    var reflectionAcknowledgment: UUID?
    var completion: Completion?
    /// Terminal entries require effect proof or an explicitly disabled owner; pending inputs remain work rather than saved errors.
    var completedSteps: [String: String]?
    var notes: [String: String]?

    struct Completion: Codable, Sendable {
        let occurredAt: Date
        let feltSummary: String?
        let droppedOptionalItems: Int?
    }

    mutating func finish(_ step: String, result: String = "done") {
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
    }

    var isSettled: Bool {
        publication == nil && lessons.isEmpty && reflection == nil && reflectionReceipt == nil && reflectionAcknowledgment == nil
            && care == nil && affect == nil && studioEntries.isEmpty && (completion == nil || completedSteps?["dreamCompleted"] != nil)
    }

    mutating func discardAfterClear() {
        publication = nil
        lessons = []
        reflection = nil
        reflectionReceipt = nil
        reflectionAcknowledgment = nil
        care = nil
        affect = nil
        studioEntries = []
        if completion != nil, completedSteps?["dreamCompleted"] == nil {
            finish("dreamCompleted", result: "skipped: mind cleared")
        }
        notes = nil
        finish("clear", result: "discarded")
    }

    var identityMarker: String { Self.identityPrefix + id.uuidString + " -->" }

    static func directory(_ root: URL) -> URL {
        root.appendingPathComponent("dream_diary/work", isDirectory: true)
    }

    func save(in root: URL) throws {
        let directory = Self.directory(root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try SwiftNativePersistenceCore.writeDataAtomicDurable(encoder.encode(self),
            to: directory.appendingPathComponent(id.uuidString + ".json"))
    }

    struct Care: Codable, Sendable {
        struct Merge: Codable, Sendable {
            let keep: UUID?
            let intoIt: [UUID]
            let why: String
        }
        struct Stance: Codable, Sendable {
            let care: UUID
            let pressure: [Int]
            let stance: CognitiveCare.Stance
        }
        let block: String
        let readAt: Date
        let keys: [String: CognitiveCare]
        let answers: [String]
        let source: String
        let clusters: [[UUID]]
        let merges: [Merge]
        let mergesMalformed: Int
        let stanceChanges: [Stance]
        let mindEpoch: UInt64?
        let selfStoryRefs: Set<String>
        let selfChangeRefs: Set<String>
        let selfPeople: Set<String>
        let traits: [CognitiveSelfKnowledge.Trait]
        let story: [CognitiveSelfKnowledge.Story]
        let people: [CognitiveSelfKnowledge.Person]

        init(_ night: CognitiveCareNight) {
            block = night.block; readAt = night.readAt; keys = night.keys; answers = night.answers; source = night.source
            clusters = night.clusters
            merges = night.merges.map { Merge(keep: $0.keep, intoIt: $0.intoIt, why: $0.why) }
            mergesMalformed = night.mergesMalformed
            stanceChanges = night.stanceChanges.map { Stance(care: $0.care, pressure: $0.pressure, stance: $0.stance) }
            mindEpoch = night.mindEpoch; selfStoryRefs = night.selfStoryRefs
            selfChangeRefs = night.selfChangeRefs; selfPeople = night.selfPeople
            traits = night.traits; story = night.story; people = night.people
        }

        var night: CognitiveCareNight {
            CognitiveCareNight(block: block, readAt: readAt, keys: keys, answers: answers, source: source,
                clusters: clusters, merges: merges.map { .init(keep: $0.keep, intoIt: $0.intoIt, why: $0.why) },
                mergesMalformed: mergesMalformed,
                stanceChanges: stanceChanges.map { .init(care: $0.care, pressure: $0.pressure, stance: $0.stance) },
                mindEpoch: mindEpoch, selfStoryRefs: selfStoryRefs, selfChangeRefs: selfChangeRefs,
                selfPeople: selfPeople, traits: traits, story: story, people: people)
        }
    }
}
