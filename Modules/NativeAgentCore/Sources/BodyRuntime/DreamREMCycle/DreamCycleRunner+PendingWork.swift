import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import PersistenceCore
import MindCore
// Blueprint: | `DreamCycleRunner+PendingWork.swift` | Publish diary sections and deliver retained effects, including owed dream happenings |

extension DreamCycleRunner {
    func retryPendingWork(delivery: DreamEffectSink?, prior: DreamRetryProgress? = nil) async -> DreamRetryProgress {
        let progress = DreamRetryProgress()
        progress.busy = prior?.busy ?? [:]
        guard !Task.isCancelled else {
            progress.errors.append((nil, Self.stopPendingWords))
            return progress
        }
        let directory = DreamPendingWork.directory(dataRoot)
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            files = []
        } catch {
            progress.errors.append((nil, "dream work discovery failed: \(error)"))
            progress.publicationUnavailable = true
            return progress
        }
        let records = await readPendingDreams(files, known: prior?.finished ?? [], progress: progress)
        progress.unfinished.subtract(progress.finished)
        do { try await MemoryStore.resolvedStorage(dataRoot: dataRoot).keepDreamLessons(of: progress.unfinished) }
        catch { progress.errors.append((nil, "finished dreams' lesson marks could not be cleared: \(error)")) }
        progress.revisited.insert(nil)
        for (file, saved) in records.sorted(by: {
            $0.1.date == $1.1.date ? $0.0.path < $1.0.path : $0.1.date < $1.1.date
        }) {
            if Task.isCancelled { progress.errors.append((nil, Self.stopPendingWords)); break }
            var work = saved
            do {
                let current = await mindEpoch()
                try Task.checkCancellation()
                let epoch = work.mindEpoch ?? current
                do {
                    if epoch < current {
                        work.discardAfterClear()
                        try work.save(in: dataRoot)
                        progress.finish(work.id)
                        progress.revisited.insert(file)
                        continue
                    }
                    if let receipt = work.reflectionReceipt {
                        guard receipt.request.reason == "dream:\(work.id.uuidString)", let judgment = receipt.judgment else {
                            throw PersistenceCoreError.ioFailure("retained reflection differs from its dream or has no judgment")
                        }
                        try judgment.validate(material: receipt.request.material, cares: receipt.request.cares)
                    }
                    try await publishPendingDream(&work, progress: progress)
                } catch {
                    if saved.publication != nil { progress.publicationUnavailable = true }
                    throw error
                }
                work = try await retryDreamLessonsAndReflection(work, epoch: epoch, file: file, delivery: delivery, progress: progress)
                work = try await retryRemainingDreamEffects(work, epoch: epoch, file: file, delivery: delivery, progress: progress)
                if work.isSettled { progress.finish(work.id) }
            } catch is CancellationError {
                progress.errors.append((nil, Self.stopPendingWords))
                break
            } catch {
                progress.errors.append((file, "\(file.path) settlement unavailable: \(error)"))
            }
            progress.revisited.insert(file)
        }
        return progress
    }

    final class DreamRetryProgress {
        var errors: [(journal: URL?, words: String)] = []
        var busy: [String: String] = [:]
        var presented: [UUID: Set<String>] = [:]
        var revisited: Set<URL?> = []
        var settled = 0
        var lessonsSaved = 0
        var finished: Set<UUID> = []
        var unfinished: Set<UUID> = []
        var publicationUnavailable = false
        var sections: [DreamDiary.Section] = []

        func finish(_ id: UUID) {
            finished.insert(id)
            busy = busy.filter { !$0.key.hasPrefix(id.uuidString + ":") }
            settled += 1
        }
    }

    private func readPendingDreams(_ files: [URL], known: Set<UUID>, progress: DreamRetryProgress) async -> [(URL, DreamPendingWork)] {
        var records: [(URL, DreamPendingWork)] = []
        for file in files {
            do {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) {
                    progress.unfinished.insert(id)
                    if known.contains(id), file.lastPathComponent == id.uuidString + ".json" {
                        progress.finished.insert(id)
                        continue
                    }
                }
                var work = try JSONDecoder().decode(DreamPendingWork.self, from: Data(contentsOf: file))
                guard file.lastPathComponent == work.id.uuidString + ".json",
                      work.date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
                    throw PersistenceCoreError.ioFailure("dream work identity differs from its path or date")
                }
                if let weight = work.weight, !(weight.isFinite && weight > 0 && weight <= 1) {
                    throw PersistenceCoreError.ioFailure("dream work weight \(weight) is outside (0, 1]")
                }
                try work.checkLessonReceipt()
                if work.compact() {
                    do { try work.save(in: dataRoot) }
                    catch { progress.errors.append((file, "\(file.path) finished dream details could not be removed: \(error)")) }
                }
                if let night = work.night { progress.presented[night, default: []].formUnion(work.presented ?? []) }
                if work.isSettled { progress.finished.insert(work.id) }
                else { records.append((file, work)) }
            } catch {
                progress.errors.append((nil, "\(file.path) settlement unavailable: \(error)"))
                progress.publicationUnavailable = true
            }
        }
        let journalIDs = progress.finished.union(records.map { $0.1.id })
        do {
            for entry in try await DreamDiary(dataRoot: dataRoot).unrested() {
                do {
                    let identities = entry.text.components(separatedBy: "\n").filter { $0.hasPrefix(DreamPendingWork.identityPrefix) }
                    for line in identities {
                        guard line.hasSuffix(" -->"),
                              let id = UUID(uuidString: String(line.dropFirst(DreamPendingWork.identityPrefix.count).dropLast(4))),
                              journalIDs.contains(id) else {
                            throw PersistenceCoreError.ioFailure("diary section's work journal is missing or unreadable")
                        }
                    }
                } catch {
                    progress.errors.append((nil, "the dream \(entry.filename ?? entry.date) saved work unavailable: \(error)"))
                }
            }
        } catch {
            progress.publicationUnavailable = true
            progress.errors.append((nil, "the held dreams could not be read: \(error)"))
        }
        return records
    }

    private func retryDreamLessonsAndReflection(_ pending: DreamPendingWork, epoch: UInt64, file: URL, delivery: DreamEffectSink?,
                                                progress: DreamRetryProgress) async throws -> DreamPendingWork {
        var work = pending
        for index in work.lessons.indices.reversed() {
            try Task.checkCancellation()
            let lesson = work.lessons[index]
            let key = work.lessonKey(lesson)
            let outcome: DreamPendingWork.LessonOutcome
            do {
                outcome = try await commitLesson(lesson, of: work)
                if outcome.state == .pending {
                    let held = DreamBusy("saved as \(outcome.memoryId ?? "a memory"); its vector is still owed")
                    work.note("lessons", error: held)
                    progress.busy[key] = "lesson for \(work.date): \(held.words)"
                    continue
                }
                if outcome.state == .archived {
                    progress.errors.append((file, "\(file.path) lesson \(lesson.from) archived: \(outcome.reason ?? "no reason recorded")"))
                } else { progress.lessonsSaved += 1 }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                progress.busy[key] = nil
                let failure = (error as? ToolFailureError) ?? (error as? MemoryStorageError)?.failure
                guard let failure, failure.status == .refused, failure.effects == .none, failure.recovery == .terminal else {
                    work.note("lessons", error: error)
                    progress.errors.append((file, "\(file.path) lesson \(lesson.from): \(error)"))
                    continue
                }
                work.finish("lesson:" + key, result: "refused")
                progress.errors.append((file, "\(file.path) lesson \(lesson.from) refused: \(failure.message)"))
                outcome = .init(lesson: key, state: .refused, unresolved: lesson.replaces ?? [], reason: failure.message)
            }
            progress.busy[key] = nil
            work.finishLesson(at: index, outcome: outcome, epoch: epoch)
            try work.save(in: dataRoot)
        }
        if !work.lessons.isEmpty { try work.save(in: dataRoot) }
        if let payload = work.lessonReceiptPayload {
            let kind = DreamPendingWork.lessonReceiptKind
            try Task.checkCancellation()
            do {
                try await receiptSink(kind, payload, epoch)
                work.acknowledgeLessonReceipt()
            } catch is CancellationError {
                throw CancellationError()
            } catch is CognitiveWriteDiscarded {
                work.discardAfterClear()
            } catch {
                work.note(kind, error: error)
                progress.errors.append((file, "\(file.path) lesson receipt failed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        if let material = work.reflection {
            let key = work.id.uuidString + ":reflection"
            try Task.checkCancellation()
            do {
                guard !material.isEmpty else { throw PersistenceCoreError.ioFailure("captured dream reflection material is empty") }
                let result = try await deliver(.reflectionJudgment(material), work: work, epoch: epoch, unfinished: progress.unfinished, sink: delivery)
                switch result {
                case .reflection(let receipt):
                    guard receipt.request.reason == "dream:\(work.id.uuidString)", receipt.judgment != nil else {
                        throw PersistenceCoreError.ioFailure("reflection returned a receipt for another dream or no judgment")
                    }
                    work.reflectionReceipt = receipt
                    work.finish("reflection.judgment")
                case .skipped(let reason):
                    work.finish("reflection.judgment", result: "skipped: " + reason)
                    work.finish("reflection.integration", result: "skipped: " + reason)
                case .done:
                    throw PersistenceCoreError.ioFailure("reflection judgment returned without a receipt")
                }
                progress.busy[key] = nil
                work.reflection = nil
            } catch let held as DreamBusy {
                work.note("reflection.judgment", error: held)
                progress.busy[key] = "reflection for \(work.date): \(held.words)"
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                progress.busy[key] = nil
                work.note("reflection.judgment", error: error)
                progress.errors.append((file, "\(file.path) reflection judgment owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        if let receipt = work.reflectionReceipt {
            try Task.checkCancellation()
            do {
                let result = try await deliver(.reflectionIntegration(receipt), work: work, epoch: epoch, unfinished: progress.unfinished, sink: delivery)
                try finishDelivery(result, step: "reflection.integration", work: &work)
                work.reflectionAcknowledgment = receipt.id
                work.reflectionReceipt = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                work.note("reflection.integration", error: error)
                progress.errors.append((file, "\(file.path) reflection integration owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        if let id = work.reflectionAcknowledgment {
            try Task.checkCancellation()
            do {
                let result = try await deliver(.reflectionAcknowledgment(id), work: work, epoch: epoch, unfinished: progress.unfinished, sink: delivery)
                try finishDelivery(result, step: "reflection.acknowledgment", work: &work)
                work.reflectionAcknowledgment = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                work.note("reflection.acknowledgment", error: error)
                progress.errors.append((file, "\(file.path) reflection acknowledgment owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        return work
    }

    private func retryRemainingDreamEffects(_ pending: DreamPendingWork, epoch: UInt64, file: URL, delivery: DreamEffectSink?,
                                            progress: DreamRetryProgress) async throws -> DreamPendingWork {
        var work = pending
        while let goal = work.goals?.first {
            try Task.checkCancellation()
            do {
                try await QuietGoals.settle(goal, night: work.date, dataRoot: dataRoot)
                work.goals?.removeFirst()
                if work.goals?.isEmpty == true { work.finish("goals") }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                work.note("goals", error: error)
                progress.errors.append((file, "\(file.path) goals reviewed this night are owed: \(error)"))
                try work.save(in: dataRoot)
                break
            }
            try work.save(in: dataRoot)
        }
        if let care = work.care {
            try Task.checkCancellation()
            do {
                let result = try await deliver(.care(care), work: work, epoch: epoch, unfinished: progress.unfinished, sink: delivery)
                try finishDelivery(result, step: "care", work: &work)
                work.care = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                work.note("care", error: error)
                progress.errors.append((file, "\(file.path) care delivery owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        if let affect = work.affect {
            try Task.checkCancellation()
            do {
                let skipped = try await integrateMood(affect: affect, dateKey: work.date, dreamId: work.id, weight: work.weight ?? 1, epoch: epoch)
                work.affect = nil
                work.finish("mood", result: skipped.map { "skipped: " + $0 } ?? "done")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                work.note("mood", error: error)
                progress.errors.append((file, "\(file.path) mood delivery owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        if !work.studioEntries.isEmpty {
            try Task.checkCancellation()
            do {
                try await receiptSink(Self.studioCitationReceiptKind, .object([
                    "date": .string(work.date), "dreamId": .string(work.id.uuidString), "trigger": .string(work.trigger.rawValue),
                    "entries": .array(work.studioEntries.map(JSONValue.string))]), epoch)
                work.studioEntries = []
                work.finish("studio.citations")
            } catch is CancellationError {
                throw CancellationError()
            } catch is CognitiveWriteDiscarded {
                work.discardAfterClear()
            } catch {
                work.note("studio.citations", error: error)
                progress.errors.append((file, "\(file.path) studio citation owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        if let completion = work.pendingCompletion {
            try Task.checkCancellation()
            do {
                let result = try await deliver(.completion(occurredAt: completion.occurredAt,
                    feltSummary: completion.feltSummary, droppedOptionalItems: completion.droppedOptionalItems),
                    work: work, epoch: epoch, unfinished: progress.unfinished, sink: delivery)
                try finishDelivery(result, step: DreamPendingWork.completionStep, work: &work)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                work.note(DreamPendingWork.completionStep, error: error)
                progress.errors.append((file, "\(file.path) dream completion owed: \(error)"))
            }
            try work.save(in: dataRoot)
        }
        return work
    }

    private func deliver(_ effect: DreamEffect, work: DreamPendingWork, epoch: UInt64, unfinished: Set<UUID>,
                         sink: DreamEffectSink?) async throws -> DreamEffectResult {
        guard let sink else { throw PersistenceCoreError.ioFailure("dream effect delivery is unavailable") }
        return try await sink(DreamDelivery(id: work.id, mindEpoch: epoch, date: work.date, trigger: work.trigger,
            force: work.force, sessionsProcessed: work.sessionsProcessed, night: work.night ?? work.id, weight: work.weight ?? 1,
            unfinished: unfinished, effect: effect))
    }

    private func finishDelivery(_ result: DreamEffectResult, step: String, work: inout DreamPendingWork) throws {
        switch result {
        case .done: work.finish(step)
        case .skipped(let reason): work.finish(step, result: "skipped: " + reason)
        case .reflection: throw PersistenceCoreError.ioFailure("\(step) returned a judgment instead of effect acknowledgment")
        }
    }

    func publishPendingDream(_ work: inout DreamPendingWork, progress: DreamRetryProgress) async throws {
        guard let publication = work.publication else { return }
        let section = try await DreamDiary(dataRoot: dataRoot).publish(publication, work: work)
        progress.sections.append(section)
        if let dreamt = section.dreamt {
            try await Attention.postChecked(Happening(.body, subject: "dream", door: Happening.dreamDoor, who: "self", words: dreamt.summary,
                once: "dream:" + section.id.uuidString, shows: dreamt.line), dataRoot: dataRoot)
        }
        work.finishPublication()
        try work.save(in: dataRoot)
    }
}
