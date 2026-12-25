import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import PersistenceCore
import MindCore
// Blueprint: | `DreamCycleRunner+PendingWork.swift` | Reconcile diary publication and deliver retained effects; a dream's publication posts it to attention as an owed happening of its own, so the dream is thought whenever the app next runs, however the night ended |

extension DreamCycleRunner {
    func retryPendingWork(delivery: DreamEffectSink?) async
        -> (settled: Int, lessonsSaved: Int, errors: [(journal: URL?, words: String)],
            discoveryUnavailable: Bool, busy: [String], revisited: Set<URL?>, dreamt: [DreamReport.Dreamt],
            presented: [UUID: Set<String>]) {
        guard !Task.isCancelled else { return (0, 0, [(nil, Self.stopPendingWords)], false, [], [], [], [:]) }
        let directory = DreamPendingWork.directory(dataRoot)
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            files = []
        } catch {
            return (0, 0, [(nil, "dream work discovery failed: \(error)")], true, [], [], [], [:])
        }
        let progress = DreamRetryProgress()
        let records = await readPendingDreams(files, progress: progress)
        var presented: [UUID: Set<String>] = [:]
        for (_, work) in records {
            if let night = work.night { presented[night, default: []].formUnion(work.presented ?? []) }
        }
        let done = Set(records.filter { $0.1.isSettled }.map { $0.1.id })
        progress.unfinished = Set(files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }).subtracting(done)
        do { try await MemoryStore.resolvedStorage(dataRoot: dataRoot).keepDreamLessons(of: progress.unfinished) }
        catch { progress.errors.append((nil, "finished dreams' lesson marks could not be cleared: \(error)")) }
        var revisited: Set<URL?> = [nil]
        for (file, saved) in records.sorted(by: {
            $0.1.date == $1.1.date ? $0.0.path < $1.0.path : $0.1.date < $1.1.date
        }) {
            if Task.isCancelled { progress.errors.append((nil, Self.stopPendingWords)); break }
            var work = saved
            guard !work.isSettled else { continue }
            do {
                let current = await mindEpoch()
                try Task.checkCancellation()
                let epoch = work.mindEpoch ?? current
                do {
                    if epoch < current {
                        work.discardAfterClear()
                        try work.save(in: dataRoot)
                        progress.settled += 1
                        revisited.insert(file)
                        continue
                    }
                    if let receipt = work.reflectionReceipt {
                        guard receipt.request.reason == "dream:\(work.id.uuidString)", let judgment = receipt.judgment else {
                            throw PersistenceCoreError.ioFailure("retained reflection differs from its dream or has no judgment")
                        }
                        try judgment.validate(material: receipt.request.material, cares: receipt.request.cares)
                    }
                    let dreamt = work.publication?.dreamt
                    try await publishPendingDream(&work)
                    if let dreamt { progress.dreamt.append(dreamt) }
                } catch {
                    if saved.publication != nil { progress.publicationUnavailable = true }
                    throw error
                }
                work = try await retryDreamLessonsAndReflection(work, epoch: epoch, file: file, delivery: delivery, progress: progress)
                work = try await retryRemainingDreamEffects(work, epoch: epoch, file: file, delivery: delivery, progress: progress)
                if work.isSettled { progress.settled += 1 }
            } catch is CancellationError {
                progress.errors.append((nil, Self.stopPendingWords))
                break
            } catch {
                progress.errors.append((file, "\(file.path) settlement unavailable: \(error)"))
            }
            revisited.insert(file)
        }
        return (progress.settled, progress.lessonsSaved, progress.errors, progress.publicationUnavailable, progress.busy, revisited,
                progress.dreamt, presented)
    }

    private final class DreamRetryProgress {
        var errors: [(journal: URL?, words: String)] = []
        var busy: [String] = []
        var settled = 0
        var lessonsSaved = 0
        var unfinished: Set<UUID> = []
        var publicationUnavailable = false
        var dreamt: [DreamReport.Dreamt] = []
    }

    private func readPendingDreams(_ files: [URL], progress: DreamRetryProgress) async -> [(URL, DreamPendingWork)] {
        var records: [(URL, DreamPendingWork)] = []
        for file in files {
            do {
                let work = try JSONDecoder().decode(DreamPendingWork.self, from: Data(contentsOf: file))
                guard file.lastPathComponent == work.id.uuidString + ".json",
                      work.date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
                    throw PersistenceCoreError.ioFailure("dream work identity differs from its path or date")
                }
                if let weight = work.weight, !(weight.isFinite && weight > 0 && weight <= 1) {
                    throw PersistenceCoreError.ioFailure("dream work weight \(weight) is outside (0, 1]")
                }
                try work.checkLessonReceipt()
                records.append((file, work))
            } catch {
                progress.errors.append((nil, "\(file.path) settlement unavailable: \(error)"))
                progress.publicationUnavailable = true
            }
        }
        let journalIDs = Set(records.map { $0.1.id })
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
            let outcome: DreamPendingWork.LessonOutcome
            do {
                outcome = try await commitLesson(lesson, of: work)
                if outcome.state == .pending {
                    let held = DreamBusy("saved as \(outcome.memoryId ?? "a memory"); its vector is still owed")
                    work.note("lessons", error: held)
                    progress.busy.append("lesson for \(work.date): \(held.words)")
                    continue
                }
                if outcome.state == .archived {
                    progress.errors.append((file, "\(file.path) lesson \(lesson.from) archived: \(outcome.reason ?? "no reason recorded")"))
                } else { progress.lessonsSaved += 1 }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let failure = (error as? ToolFailureError) ?? (error as? MemoryStorageError)?.failure
                guard let failure, failure.status == .refused, failure.effects == .none, failure.recovery == .terminal else {
                    work.note("lessons", error: error)
                    progress.errors.append((file, "\(file.path) lesson \(lesson.from): \(error)"))
                    continue
                }
                let input = JSONValue.array([.string(lesson.lesson), .string(lesson.from), .string(lesson.kind)])
                work.finish("lesson:" + (try input.serialize(pretty: false)), result: "refused: \(failure.message)")
                progress.errors.append((file, "\(file.path) lesson \(lesson.from) refused: \(failure.message)"))
                outcome = .init(lesson: work.lessonKey(lesson), state: .refused, unresolved: lesson.replaces ?? [], reason: failure.message)
            }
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
                work.reflection = nil
            } catch let held as DreamBusy {
                work.note("reflection.judgment", error: held)
                progress.busy.append("reflection for \(work.date): \(held.words)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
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
                let result = try await deliver(.care(care.night), work: work, epoch: epoch, unfinished: progress.unfinished, sink: delivery)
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

    func publishPendingDream(_ work: inout DreamPendingWork) async throws {
        guard let publication = work.publication else { return }
        try await DreamDiary(dataRoot: dataRoot).publish(publication, date: work.date, identity: work.identityMarker)
        if let dreamt = publication.dreamt {
            try await Attention.postChecked(Happening(.body, subject: "dream", door: Happening.dreamDoor, who: "self", words: dreamt.summary,
                once: "dream:" + work.id.uuidString, shows: dreamt.line), dataRoot: dataRoot)
        }
        work.finishPublication()
        try work.save(in: dataRoot)
    }
}
