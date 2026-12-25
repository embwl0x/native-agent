import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DreamCycleRunner+Lessons.swift` | A dream's lesson becomes one memory however often the night is retried: found by its own mark before it is written, which lasts until the dream's journal is done, it replaces only text the dream reviewed, and one that came of an ask keeps that ask's id, never its words |

extension DreamCycleRunner {
    func commitLesson(_ lesson: DreamLesson, of work: DreamPendingWork) async throws -> DreamPendingWork.LessonOutcome {
        let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot), key = work.lessonKey(lesson)
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        if let landed = try await storage.dreamLesson(key) { return settled(landed, lesson: lesson, key: key) }
        let reviewed = lesson.reviewed ?? [:]
        let current = try await memory.uniqueContextRecords(ids: Array(reviewed.keys)).values.map(\.record)
            .filter { SHA256Hex.of(utf8: $0.text) == reviewed[$0.id] }
        let replacing = DreamMemoryReading.eligible(current, dataRoot: dataRoot).map(\.id)
        do {
            try await write(lesson, key: key, replacing: replacing, reviewed: reviewed, work: work, memory: memory)
        } catch let stale as ToolFailureError where stale.code == "memory_supersession_stale" && !replacing.isEmpty {
            try await write(lesson, key: key, replacing: [], reviewed: [:], work: work, memory: memory)
        }
        guard let landed = try await storage.dreamLesson(key) else {
            throw PersistenceCoreError.ioFailure("the saved lesson could not be read back")
        }
        return settled(landed, lesson: lesson, key: key)
    }

    private func write(_ lesson: DreamLesson, key: String, replacing: [String], reviewed: [String: String], work: DreamPendingWork,
                       memory: MemoryStore) async throws {
        var evidence: [String: JSONValue] = ["speaker": .string("self"), "words": .string(lesson.from)]
        evidence["ask"] = Met.ask(in: lesson.from).map(JSONValue.string)
        _ = try await memory.storeWithOutcome(content: lesson.lesson, source: "dream:\(work.date)", metadata: .object([
            "kind": .string(lesson.kind == "how" ? "skill" : "fact"),
            "lesson_kind": .string(lesson.kind),
            MemoryStorage.dreamLessonKey: .string(key),
            "dream": .string("dream_diary/\(work.date).md"),
            "evidence": .object(evidence),
        ]), supersedes: replacing, reviewed: reviewed, corrects: nil, correctionReason: nil, context: MemoryWriteContext(
            material: work.sourcePeerIds ?? ["unattributed dream material"], telling: MemoryRoot.Telling(how: .inferred, by: "self"),
            lifecycle: MemoryLifecycle.inferred))
    }

    private func settled(_ landed: MemoryStorage.DreamLessonRow, lesson: DreamLesson, key: String) -> DreamPendingWork.LessonOutcome {
        let row = landed.memory, own = row.metadata?.objectValue?[MemoryStorage.dreamLessonKey] == .string(key)
        let state: DreamPendingWork.LessonOutcome.State = row.status != "active" ? .archived
            : MemoryStorage.metadataFlag(row.metadata, MemoryStorage.pendingAdmissionKey) ? .pending : own ? .admitted : .folded
        return .init(lesson: key, state: state, memoryId: row.id,
                     unresolved: (lesson.replaces ?? []).filter { !landed.replaced.contains($0) && $0 != row.id },
                     reason: state == .archived ? row.metadata?.objectValue?["archived_reason"]?.stringValue : nil)
    }
}
