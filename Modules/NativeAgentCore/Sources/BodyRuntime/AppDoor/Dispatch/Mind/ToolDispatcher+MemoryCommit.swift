import DeskCore
import Foundation
import MindCore
import struct MindCore.MemoryRecord
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+MemoryCommit.swift` | Commit, correction, agreement and trace evidence |

extension ToolDispatcher {
    func impl_commit_memory(turn: Turn, invocation: ChatToolInvocation, input: CommitMemoryArgs) async throws -> JSONValue {
        let provenance = input.provenanceArguments
        let tellers = try PeerDataTaintDispatcher.commitTellers(provenance, turn: turn)
        let pointer = PeerTurnEffectPolicy.userMessage(provenance)
        let commit = try memoryCommitRequest(input, attested: tellers != nil || pointer != nil)
        let supersedes = commit.supersedes, kind = commit.kind, text = commit.text, validatedTopics = commit.validatedTopics
        let since = commit.telling?.since
        let quoted = await commit.telling?.how == .told && turn.wordsRead?.before.isEmpty == false
            ? turn.personsAsk?()?.holds(wordsOf: text) == true : false
        let source = try await userTelling(pointer, text: text, turn: turn)
        let telling = source != nil ? MemoryDataProvenance.toldByPerson(dataRoot: dataRoot)
            : commit.telling.map { MemoryRoot.Telling(how: $0.how, by: $0.by, since: $0.since, quoted: quoted) }
        var meta = memoryCommitMetadata(turn: turn, input: input, commit: commit, source: source)
        let names = input.person ?? []
        if names.count > 1 {
            guard commit.telling?.how == .verified, MemoryDataProvenance.through(turn: turn).isEmpty,
                  MemoryPersonNames.verified(names, in: MemoryTextClip.memoryDisplayText(text, kind: kind)) else {
                throw ToolFailureError("Give separate exact names in text for one person I verified directly. Omit person for other sources.",
                    argumentPath: "args.person", effects: .none, status: .refused, recovery: .correctArguments)
            }
            meta[MemoryPersonNames.key] = .array(names.map(JSONValue.string))
        }

        let outcome: MemoryStore.WriteOutcome
        let corrects = input.corrects
            .map { $0.id.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let correctionReason = input.correctionReason
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        do {
            outcome = try await memoryV2.storeWithOutcome(
                content: text,
                source: "chat.commit_memory",
                metadata: .object(meta),
                supersedes: supersedes,
                corrects: corrects,
                correctionReason: correctionReason,
                context: .init(turn: turn, senseReads: invocation.senseRead?.senseReads ?? invocation.senseReads,
                               telling: tellers == nil ? (telling ?? MemoryRoot.Telling(how: .kept)) : nil, tellers: tellers, recordedUser: source != nil)
            )
        } catch {
            return Self.memoryFailure(error)
        }

        let record = outcome.record
        invocation.reportCommittedID?("commit_memory", record.id)
        await emitMemoryCommitTrace(
            turn: turn,
            id: record.id,
            kind: record.memoryKind ?? kind ?? MemoryKindStamp.defaultKind,
            source: "chat.commit_memory",
            textLength: text.count
        )
        for id in outcome.superseded {
            await invocation.preparedContext?.recordAppliedMemoryCorrection(recordID: id, replacementID: record.id)
        }

        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [record.extras])
        let firstKnown = MemoryDataProvenance.firstKnown(record.extras, trust: trust)
        var payload = MemorySaved(memory: MemoryEntry(record, trust: trust))
        if !names.isEmpty, payload.memory.person != names {
            payload.save.personNote = names.count == 1 ? "One name links to nothing, so it stays in the text alone."
                : "I saved the fact without adding these names. Check the original evidence with memory.recall."
        }
        payload.save.layer = record.layer ?? "semantic"
        payload.memory.kind = record.memoryKind ?? kind ?? MemoryKindStamp.defaultKind
        payload.memory.since = firstKnown
        if let teller = tellers?.first, tellers?.count == 1, input.roots?.isEmpty != false {
            let name = MemoryDataProvenance.attestedTellerName(teller, trust: trust) ?? teller, by = input.provenanceBy?.trimmedNonEmpty
            if by.map({ [teller, String(teller.dropFirst(5)), name].map { $0.lowercased() }.contains($0.lowercased()) }) != true {
                payload.save.tellerNote = "Kept as told by \(name), the one agent whose words reach this turn" + (by.map { ", not by \($0)." } ?? ".")
            }
        }
        if input.validFrom != nil || input.validTo != nil {
            payload.memory.temporal = .init(from: record.validFrom, to: record.validTo, observed: record.observedAt)
        }
        let first = firstKnown.flatMap(MemoryRecallScoring.parseTimestamp)
        if let since, first.map({ abs($0.timeIntervalSince(since)) >= 1 }) != false {
            payload.save.sinceNote = """
                These words were already kept, so they keep that memory's first time (\(firstKnown ?? "unreadable")); a time moves back only \
                for words no untrusted agent steered.
                """
        }
        var archived = false
        switch outcome.disposition {
        case .saved: break
        case .pendingVector(let note): payload.save.vectorPending = note
        case .archived:
            archived = true
            payload.save.archived = true
        }
        if let corrects, !supersedes.contains(corrects) {
            let applied = outcome.superseded.contains(corrects)
            let pending = outcome.pendingSupersessions.contains(corrects)
            if applied || pending {
                payload.save.correction = .init(correctedId: corrects, applied: applied, pendingAdmission: pending,
                    note: applied
                        ? "Old memory marked corrected. It leaves ranked recall and what comes to mind; its record stays readable by id as history."
                        : "Replacement saved pending vector admission. Correction will apply atomically if the target still matches when admitted.")
            }
        }
        if !supersedes.isEmpty {
            let applied = outcome.superseded.filter { supersedes.contains($0) }
            let pending = outcome.pendingSupersessions.filter { supersedes.contains($0) }
            if !applied.isEmpty { payload.save.superseded = applied }
            if !pending.isEmpty { payload.save.supersedesOnceAdmitted = pending }
        } else if let validatedTopics {
            await tellExistingAgreements(turn: turn, record: record, validatedTopics: validatedTopics, in: &payload.save)
        }
        if supersedes.isEmpty, corrects == nil, kind == "correction" || kind == "instruction" {
            await tellPossibleMatches(turn: turn, record: record, text: text, in: &payload.save)
        }
        let savedTopics = Set(JSONValue.trimmedStringArray(record.extras?.objectValue?["context_topics"]).map { $0.lowercased() })
        let savedKind = record.memoryKind ?? kind
        let isAgreement = savedKind.map { MemoryKindStamp.agreementKinds.contains($0) } == true
        if let validatedTopics {
            let supplied = validatedTopics.compactMap(\.stringValue)
            let unsaved = supplied.filter { !savedTopics.contains($0.lowercased()) }
            if !unsaved.isEmpty {
                if isAgreement { payload.save.unsavedContextTopics = unsaved }
                else { payload.save.unsavedContextTopicCount = unsaved.count }
            }
            if isAgreement {
                payload.save.comesToMindFor = supplied.filter { savedTopics.contains($0.lowercased()) }
            }
        }
        if let savedKind, isAgreement, savedTopics.isEmpty, !archived {
            payload.save.scopeNote = "I recall this \(savedKind) by wording. Set context_topics to bring it to mind by subject."
        }
        if let kind, MemoryKindStamp.agreementKinds.contains(kind), let savedKind = record.memoryKind, savedKind != kind,
           record.extras?.objectValue?["pinned"] == .bool(true) {
            payload.save.kindNote = "These words are a pinned memory, so they keep their kind \(savedKind); the save added its provenance."
        }
        return try payload.answer(status: "ok", ["effects": .string("occurred")])
    }

    private func memoryCommitRequest(_ input: CommitMemoryArgs, attested: Bool) throws -> MemoryCommitRequest {
        var problems: [String] = []
        let ids = (input.supersedes ?? []).map { $0.id.trimmingCharacters(in: .whitespacesAndNewlines) }
        if ids.contains("") { problems.append("'supersedes' must be an array of non-empty memory ids") }
        let supersedes = Set(ids).sorted()
        let kind = input.kind
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { problems.append("'text' must be a non-empty string") }

        var validatedTopics: [JSONValue]?
        if let topics = input.contextTopics {
            do { validatedTopics = try MemoryCommitArguments.contextTopics(.array(topics.map(JSONValue.string)), kind: kind) }
            catch { problems.append(error.localizedDescription) }
        }
        func numeric(_ value: Double?, _ key: String, omitted: Double) -> Double {
            guard let value else { return omitted }
            guard value.isFinite, (0...1).contains(value) else {
                problems.append("'\(key)' must be a finite number in 0...1")
                return omitted
            }
            return value
        }
        let confidence = numeric(input.confidence, "confidence", omitted: 0.8)
        let importance = numeric(input.importance, "importance", omitted: 0.5)
        var telling: MemoryRoot.Telling?
        do {
            if !attested {
                telling = try Self.telling(how: input.provenance, by: input.provenanceBy, since: input.since,
                                           names: ("provenance", "provenance_by", "since"))
            }
        } catch let failure as ToolFailureError where !problems.isEmpty {
            problems.append(failure.message)
        }
        func validityDate(_ value: String?) -> Date? {
            guard let value, value.utf8.count <= 64 else { return nil }
            return MemoryRecallScoring.parseTimestamp(value)
        }
        let validFrom = validityDate(input.validFrom)
        let validTo = validityDate(input.validTo)
        if input.validFrom != nil, validFrom == nil { problems.append("'valid_from' must be an ISO-8601 date-time") }
        if input.validTo != nil, validTo == nil { problems.append("'valid_to' must be an ISO-8601 date-time") }
        if let validFrom, let validTo, validTo < validFrom { problems.append("'valid_to' must not precede 'valid_from'") }
        let hasCorrectionTarget = input.corrects.map { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true
        if let validFrom, validFrom > Date(), !supersedes.isEmpty || hasCorrectionTarget {
            problems.append("'valid_from' must have begun when replacing an existing memory")
        }

        guard problems.isEmpty else {
            throw ToolFailureError("memory.commit rejected \(problems.count) argument problem(s): " + problems.joined(separator: "; "),
                argumentPath: "args", effects: .none, status: .refused, recovery: .correctArguments)
        }
        return MemoryCommitRequest(supersedes: supersedes, kind: kind, text: text, validatedTopics: validatedTopics, confidence: confidence,
            importance: importance, telling: telling)
    }

    private struct UserTelling {
        let session: String
        let message: String
        let turn: String
        let at: Date
    }

    private func userTelling(_ pointer: String?, text: String, turn: Turn) async throws -> UserTelling? {
        guard let pointer else { return nil }
        let refusal = ToolFailureError("I couldn't verify these words. " + PeerTurnEffectPolicy.userProof,
            argumentPath: "args.provenance_by", effects: .none, code: "memory_teller_steered", status: .refused, recovery: .correctArguments)
        guard let place = HistoryPlace(reference: pointer, session: nil), let room = place.session,
              NativeAgentChatSessionID.normalizedPathComponent(room) == room else { throw refusal }
        func inScope(_ id: String) -> Bool {
            if !turn.untrustedSteering || ChatToolSessionInjection.currentSession(turn: turn) == room { return true }
            guard let step = turn[WorkConversation.Wake.self]?.item.step else { return false }
            return step.session == room && step.turn == id
        }
        let store = ExperienceStore.at(dataRoot)
        let link = try await ChatHistoryIndex.shared(dataRoot: dataRoot).messageTurn(place.reference, exact: true)
        guard link.issue == nil, let id = link.turn, link.session == room, inScope(id),
              let heard = try store.recordedExperience(id), heard.kind == .heard else { throw refusal }
        let archive = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
        guard !archive.unavailableSessionIDs.contains(room) else { throw refusal }
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: room, archived: archive.files)
        let reader = SessionHistoryReader(dataRoot: dataRoot)
        var found: HistoryChatMessage?
        for (_, file) in files {
            let read = try await reader.messagesWithStats(forSessionId: room, transcriptURL: file)
            guard read.stats.mode == "full", !read.stats.truncated, read.stats.malformedRowCount == 0,
                  read.stats.invalidShapeRowCount == 0 else { throw refusal }
            for row in read.messages where row.savedMessageID == link.message {
                guard found == nil else { throw refusal }
                found = row
            }
        }
        guard inScope(id), let row = found, row.role == "user", let at = row.recordedDate,
              let metadata = try row.opened()["metadata"]?.objectValue,
              row.row.savedSession == room, ConversationHistory.unsteered(metadata),
              MessageAttribution.recorded(in: metadata)?.speaker == .owner,
              row.directWords != nil, try Self.wordsAsSent(row).trimmedNonEmpty == text else { throw refusal }
        let receipt = try MessageDelivery.reader(of: row)
        guard receipt == nil || receipt?.turnID == id else { throw refusal }
        if let receipt, receipt.runID != row.savedRunID {
            guard row.savedRunID != nil, link.additions?.contains(where: { $0.message == link.message }) == true,
                  heard.evidence.contains(.init(source: "run", id: receipt.runID)),
                  heard.owes["answer"]?.to == "conversation:" + room else { throw refusal }
        } else {
            guard heard.attribution?.speaker == .owner, heard.evidence.contains(TurnRunner.transcriptRef(room, link.message)) else { throw refusal }
        }
        return UserTelling(session: room, message: link.message, turn: id, at: at)
    }

    private func memoryCommitMetadata(turn: Turn, input: CommitMemoryArgs, commit: MemoryCommitRequest, source: UserTelling?) -> [String: JSONValue] {
        let confidence = commit.confidence, importance = commit.importance, kind = commit.kind, since = commit.telling?.since
        let validatedTopics = commit.validatedTopics, text = commit.text
        let tags = (input.tags ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        var meta: [String: JSONValue] = [
            "confidence": .double(confidence),
            "importance": .double(importance),
        ]
        if let kind { meta["kind"] = .string(kind) }
        if !tags.isEmpty {
            meta["tags"] = .array(tags.map { .string($0) })
        }
        meta.merge(MemoryDataProvenance.turnMetadata(turnId: turn.id, origin: turn.afterTurnOrigin)) { current, _ in current }
        if let source { meta["turn_at"] = .string(NativeTimestampFormat.fractionalZulu(source.at)) }
        let origin = turn.afterTurnOrigin
        meta.merge(MemoryDataProvenance.sourceMetadata(sessionId: source?.session ?? origin?.sessionId, messageId: source?.message ?? origin?.messageId,
            turnId: source?.turn ?? turn.id, at: source?.at ?? since ?? origin?.occurredAt ?? Date(),
            speaker: source == nil ? "self" : "user", words: source == nil ? nil : text)) { current, _ in current }
        if input.validFrom != nil || input.validTo != nil {
            meta[MemoryStorage.explicitValidityKey] = .bool(true)
            meta["valid_from"] = input.validFrom.map(JSONValue.string)
            meta["valid_to"] = input.validTo.map(JSONValue.string)
        }
        if let validatedTopics {
            meta["context_topics"] = .array(validatedTopics)
        }
        if kind == "correction" {
            meta["lesson"] = .string(MemoryRecoveryReadout.lesson(metadata: .object(meta), text: text))
        }
        return meta
    }

    private func tellExistingAgreements(turn: Turn, record: MemoryRecord, validatedTopics: [JSONValue], in save: inout MemorySaved.Save) async {
        let topics = Set(validatedTopics.compactMap { value -> String? in
            guard case .string(let topic) = value else { return nil }
            return topic.lowercased()
        })
        do {
            try Task.checkCancellation()
            let records = try await memoryV2.listMemory(kind: nil)
            try Task.checkCancellation()
            let now = Date()
            let existing = records.filter { row in
                guard row.id != record.id, (row.status ?? "active") == "active",
                      MemoryLifecycle.isRecallEligible(row.lifecycle),
                      !MemoryStorage.metadataFlag(row.extras, MemoryStorage.pendingAdmissionKey),
                      MemoryRecallScoring.hasStarted(validFrom: row.validFrom, at: now),
                      let disclosure = MemoryRecordDisclosurePolicy.classify(row, at: now),
                      disclosure.permits(surface: turn.runtime?.surface ?? "chat", personaID: record.personaId)
                else { return false }
                let rowTopics = Set(JSONValue.trimmedStringArray(row.extras?.objectValue?["context_topics"]).map { $0.lowercased() })
                return !rowTopics.isEmpty && rowTopics == topics
            }.sorted {
                let left = MemoryRecallScoring.parseTimestamp($0.updatedAt ?? $0.createdAt) ?? .distantPast
                let right = MemoryRecallScoring.parseTimestamp($1.updatedAt ?? $1.createdAt) ?? .distantPast
                return left == right ? $0.id < $1.id : left > right
            }
            var remaining = Self.recallContentBudgetChars
            let agreementTrust = MemoryDataProvenance.reading(dataRoot: dataRoot, Array(existing.prefix(8)).map(\.extras))
            save.existingAgreements = existing.prefix(8).map { row in
                var entry = Self.nearMemory(row, trust: agreementTrust, remaining: &remaining)
                entry.origin = .init(MemoryMoments.recallOrigin(source: row.sourceRunId, metadata: row.extras, dataRoot: dataRoot))
                return entry
            }
            save.existingAgreementsCount = existing.count
            if existing.count > 8 {
                save.existingAgreementsMore = DoorCall("memory.recall", ["query": .string(topics.sorted().joined(separator: " "))])
            }
            if !existing.isEmpty {
                save.agreementNote = """
                    These active records declare the same subject/scope; they are not automatically replacements. If the new decision \
                    explicitly changes one, use its id with supersedes or corrects. The old rule then stays in history and leaves automatic \
                    context. Similarity and age grant no authority.
                    """
            }
        } catch {
            save.existingAgreementsError = Self.memoryPostSaveLookupError("existing-agreement lookup", error)
        }
    }

    private static func nearMemory(_ record: MemoryRecord, trust: MemoryDataProvenance.TrustRead, remaining: inout Int) -> MemoryEntry {
        var entry = MemoryEntry(id: record.id, steered: record.extras, trust: trust)
        entry.kind = record.memoryKind
        entry.createdAt = record.createdAt
        let wording = record.wording
        if wording.count <= remaining {
            entry.text = wording
            remaining -= wording.count
        } else {
            entry.truncated = true
            entry.fullChars = wording.count
            entry.readMore = MemoryEntry.recall(record.id)
        }
        return entry
    }

    private func tellPossibleMatches(turn: Turn, record: MemoryRecord, text: String, in save: inout MemorySaved.Save) async {
        do {
            try Task.checkCancellation()
            let recalled = try await memoryV2.recall(MemoryV2RecallRequest(text: text, topK: 6, surface: turn.runtime?.surface ?? "chat"),
                                                     recordingUsage: false)
            try Task.checkCancellation()
            let near = recalled.scored.map(\.record).filter {
                $0.id != record.id && ($0.status ?? "active") == "active" && MemoryLifecycle.isRecallEligible($0.lifecycle)
                    && !MemoryStorage.metadataFlag($0.extras, MemoryStorage.pendingAdmissionKey)
            }
            var remaining = Self.recallContentBudgetChars
            let nearTrust = MemoryDataProvenance.reading(dataRoot: dataRoot, near.map(\.extras))
            save.possibleMatches = near.map { Self.nearMemory($0, trust: nearTrust, remaining: &remaining) }
            if !near.isEmpty {
                save.detail = "I retired nothing. To replace a match, repeat the same text and scope with its id in corrects."
            }
        } catch {
            save.possibleMatchesError = Self.memoryPostSaveLookupError("possible-match lookup", error)
        }
    }

    private static func memoryPostSaveLookupError(_ lookup: String, _ error: Error) -> String {
        error is CancellationError ? "Saved. The \(lookup) was interrupted." : "Saved. The \(lookup) failed (\(error))."
    }

    private func emitMemoryCommitTrace(
        turn: Turn,
        id: String,
        kind: String,
        source: String,
        textLength: Int
    ) async {
        let payload: JSONValue = .object([
            "id": .string(id),
            "kind": .string(kind),
            "source": .string(source),
            "textLength": .int(Int64(textLength)),
            "turnId": .string(turn.id),
        ])
        let event = TurnTraceEvent(kind: "memory.commit", title: "commit_memory", status: "ok",
            payload: payload, createdAt: NativeTimestampFormat.plainZulu(Date()), turnId: turn.id, turn: turn)
        if TurnTraceContext.turnId != nil { TurnTraceBus.fire(event, on: TurnTraceContext.bus ?? .shared) }
        else { await TurnTracePersistLane(dataRootOverride: dataRoot).append(event) }
    }
}

private struct MemoryCommitRequest {
    let supersedes: [String]
    let kind: String?
    let text: String
    let validatedTopics: [JSONValue]?
    let confidence: Double
    let importance: Double
    let telling: MemoryRoot.Telling?
}
