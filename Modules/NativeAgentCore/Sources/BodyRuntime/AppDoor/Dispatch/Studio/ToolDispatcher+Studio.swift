import MindCore
import MacNerves
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+Studio.swift` | `ToolDispatcher`; durable journal; derived failures |


extension ToolDispatcher {

    func impl_studio_shelf(turn: Turn, input: StudioShelfReadArgs, surface: String) async -> JSONValue {
        guard MemoryRecordDisclosurePolicy.localPrivateSurfaces.contains(MemoryRecordDisclosurePolicy.canonicalSurface(surface)) else {
            return .object(["status": .string("refused"), "reason": .string("The working shelf is available only on private surfaces.")])
        }
        do {
            let shelf = StudioWorkingShelf(dataRoot: dataRoot)
            let result = try await shelf.read { ref in
                if let scheme = URL(string: ref)?.scheme, scheme.lowercased() != "file" {
                    return "Availability not checked; open explicitly"
                }
                let path = ref.hasPrefix("file://") ? URL(string: ref)?.path : ref
                guard let path else { return "unresolved" }
                do {
                    let candidate = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                    let generated = self.dataRoot.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("generated_images")
                    let tail = NativeAgentWorkspaceRoot.relativePath(candidate.path, under: generated.path)
                    let url = tail != nil && tail != "" ? candidate : try await self.resolveTrustedFilePath(turn: turn, path)
                    try self.requireNonSensitiveReadPath(turn: turn, url, tool: "studio_shelf_read")
                    guard FileManager.default.fileExists(atPath: url.path) else { return "missing" }
                    return FileManager.default.isReadableFile(atPath: url.path) ? "local-present" : "inaccessible"
                } catch { return "inaccessible" }
            }
            let answer = try result.answer(status: "ok")
            let text = String(decoding: try answer.serializedData(pretty: false), as: UTF8.self)
            guard ChatSecretRedactor.redactText(text) == text else {
                throw StudioWorkingShelf.Refusal(message: "The shelf contains protected content and cannot be returned verbatim. The selection is unchanged.")
            }
            return answer
        } catch {
            return .object(["status": .string("refused"), "reason": .string(error.localizedDescription)])
        }
    }

    func impl_studio_shelf_set(turn: Turn, input: StudioShelfSetArgs, surface: String, preview: Bool = false) async -> JSONValue {
        guard MemoryRecordDisclosurePolicy.localPrivateSurfaces.contains(MemoryRecordDisclosurePolicy.canonicalSurface(surface)) else {
            return .object(["status": .string("refused"), "reason": .string("The working shelf is available only on private surfaces.")])
        }
        do {
            let shelf = StudioWorkingShelf(dataRoot: dataRoot)
            let slots = try StudioWorkingShelf.validatedSlots(input.slots.map { fields in
                StudioWorkingShelf.Slot(entryID: fields.entryID, title: fields.title, sentence: fields.selectedSentence,
                    quoteField: fields.quoteField, limitation: fields.limitation)
            })
            if preview {
                try await shelf.validateReplacement(slots)
                return .object(["status": .string("would"), "effects": .string("none")])
            }
            try await shelf.replace(slots)
            return try ReceiptAnswer().answer(status: "ok", ["effects": .string("occurred")])
        } catch {
            return .object(["status": .string("refused"), "reason": .string(error.localizedDescription)])
        }
    }

    func studioStore() -> StudioStore {
        StudioStore(dataRoot: dataRoot)
    }

    private func studioRefusal(_ error: StudioError) -> JSONValue {
        .object([
            "status": .string("refused"),
            "effects": .string("none"),
            "reason": .string(error.errorDescription ?? "\(error)"),
        ])
    }


    func impl_studio_consult(input: StudioConsultArgs) async throws -> JSONValue {
        do {
            let consult = try await studioStore().fileConsult(
                artifactRefs: input.artifactRefs ?? [],
                description: input.description,
                portionAvailable: input.portionAvailable,
                question: input.question,
                projectContext: input.projectContext,
                stage: input.stage,
                constraints: input.constraints,
                priorDiscussion: input.priorDiscussion,
                descriptionOnly: (input.descriptionOnly ?? false)
            )
            return try ConsultEntry(consult, detail: consult.descriptionOnly
                ? "Filed as description-only: it can be critiqued, but it can never enter the journal as an encounter."
                : "Filed. Nothing was written to the journal — journal it separately if it is worth keeping.")
                .answer(status: "ok", ["effects": .string("occurred")])
        } catch let error as StudioError {
            return studioRefusal(error)
        }
    }


    func impl_studio_consult_read(input: StudioConsultReadArgs) async throws -> JSONValue {
        let id = input.consultID
        do {
            let consult = try await studioStore().readConsult(id: id)
            return try ConsultEntry(consult).answer(status: "ok")
        } catch let error as StudioError {
            return studioRefusal(error)
        }
    }


    func impl_studio_journal(turn: Turn, input: StudioJournalArgs, surface: String) async throws -> JSONValue {
        guard try await !listAvailableToolSchemas(named: ["studio_journal"], turn: turn, surface: surface).isEmpty else {
            throw ToolFailureError("Studio journal schema is unavailable.", effects: .none)
        }
        guard let title = input.work.title.trimmedNonEmpty else { return studioRefusal(.journalWorkTitleMissing) }
        let work = StudioWork(title: title, creator: input.work.creator.trimmedNonEmpty, medium: input.work.medium.trimmedNonEmpty,
            date: input.work.date.trimmedNonEmpty, version: input.work.version.trimmedNonEmpty, edition: input.work.edition.trimmedNonEmpty)
        let reception = StudioReception(how: input.reception?.how.trimmedNonEmpty, wholeOrPart: input.reception?.wholeOrPart.trimmedNonEmpty)
        guard let originName = input.origin.kind.trimmedNonEmpty else {
            let kinds = StudioOriginKind.argumentValues.joined(separator: "|")
            throw AutonomyGateError.toolDenied(reason: "studio_journal: origin is required — {kind: \(kinds), ref?}")
        }
        let ref = input.origin.ref.trimmedNonEmpty
        guard let originKind = StudioOriginKind(rawValue: originName.lowercased()) else {
            return studioRefusal(.unknownOriginKind(originName))
        }
        let origin = StudioOrigin(kind: originKind, ref: ref)
        guard let stanceName = input.stance.kind.trimmedNonEmpty else {
            let kinds = StudioStance.argumentValues.joined(separator: "|")
            throw AutonomyGateError.toolDenied(reason: "studio_journal: stance is required — {kind: \(kinds), reason?}")
        }
        guard let stanceKind = StudioStance(rawValue: stanceName.lowercased()) else {
            return studioRefusal(.unknownStanceKind(stanceName))
        }
        let stance = StudioStanceValue(kind: stanceKind, reason: input.stance.reason.trimmedNonEmpty)
        var relations: [StudioRelation] = []
        for fields in input.relations ?? [] {
            guard let kind = StudioRelationKind(rawValue: fields.kind) else { return studioRefusal(.unknownRelationKind(fields.kind)) }
            guard let id = fields.entryID.trimmedNonEmpty else { return studioRefusal(.relationMissingEntryId) }
            relations.append(StudioRelation(kind: kind, entryId: id))
        }
        do {
            let entry = try await studioStore().appendJournalEntry(
                encounteredAt: nonblankDoorText(input.encounteredAt),
                work: work,
                reception: reception,
                artifactRefs: input.artifactRefs ?? [],
                origin: origin,
                response: input.response,
                stance: stance,
                relations: relations,
                tags: input.tags ?? []
            )
            let graph = await settle { [self] in await studioJournalDidAppend(entry) }
            let choices = await StudioCanonChoices.journal(turn: turn, surface: surface)
            var filed = JournalFiled(entry: choices.entry(entry))
            let failures = graph.failures + [choices.failure].compactMap { $0 }
            if !failures.isEmpty { filed.derivedFailures = failures }
            if let report = graph.report, report.graphAvailable {
                filed.graph = JournalGraph(works: report.worksIndexed, creators: report.creatorsIndexed, edges: report.edgesWritten,
                    unresolvedRelations: report.unresolvedRelations)
            }
            return try filed.answer(status: "ok", ["effects": .string("occurred")])
        } catch let error as StudioError {
            return studioRefusal(error)
        }
    }


    func impl_studio_journal_amend(turn: Turn, input: StudioJournalAmendArgs, surface: String) async throws -> JSONValue {
        guard try await !listAvailableToolSchemas(named: ["studio_journal_amend"], turn: turn, surface: surface).isEmpty else {
            throw ToolFailureError("Studio amendment schema is unavailable.", effects: .none)
        }
        let entryId = input.entryID
        do {
            let (amendment, entry) = try await studioStore().appendJournalAmendment(
                entryId: entryId,
                reason: input.reason,
                supersedes: input.supersedes,
                correction: input.correction
            )
            await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                namespace: "studio",
                stableID: entry.id,
                operation: .changed,
                canonicalLocator: studioStore().journalPath.standardizedFileURL.path,
                reason: "studio_journal_entry_amended"
            ))
            let choices = await StudioCanonChoices.journal(turn: turn, surface: surface)
            return try JournalFiled(entry: choices.entry(entry), amendmentID: amendment.id, amendedAt: amendment.amendedAt,
                detail: amendment.supersedes == nil
                    ? "Correction appended. The entry is unchanged on disk; it now reads with a dated correction block at the end."
                    : "Passage superseded. The original wording is kept and struck through, with your correction, its date and its reason beside it.",
                derivedFailures: choices.failure.map { [$0] })
                .answer(status: "ok", ["effects": .string("occurred")])
        } catch let error as StudioError {
            return studioRefusal(error)
        }
    }


    @discardableResult
    private func studioJournalDidAppend(_ entry: StudioJournalEntry) async -> (report: StudioGraphIndexReport?, failures: [String]) {
        var report = await indexStudioJournalIntoGraph(reason: "entry_filed")
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "studio",
            stableID: entry.id,
            operation: .changed,
            canonicalLocator: studioStore().journalPath.standardizedFileURL.path,
            reason: "studio_journal_entry_filed"
        ))
        if let studioJournalBus {
            await studioJournalBus.publish(entry)
        } else {
            report.failures.append("""
                Studio entry \(entry.id) is durable, but this dispatcher has no cognitive journal bus. Wire the owning runtime's studioJournalBus \
                at dispatcher assembly.
                """)
        }
        return report
    }

    @discardableResult
    private func indexStudioJournalIntoGraph(reason: String) async -> (report: StudioGraphIndexReport?, failures: [String]) {
        do {
            let store = studioStore()
            return try await DurableFiles.withFileLock(store.journalPath) {
                let revision = SnapshotTailOpLog.fileStamp(store.journalPath)
                let entries = try await store.journalEntriesIncludingArchive()
                guard !entries.isEmpty else { return (nil, []) }
                let indexer = try KnowledgeGraphIndexer(
                    memorySQLitePath: dataRoot
                        .appendingPathComponent("memory/memory.sqlite")
                        .standardizedFileURL
                )
                let report = try await indexer.indexStudioJournal(entries)
                let (_, readFailure, persistenceFailure) = await StudioCanonTending.publishAudit(
                    entries: entries, indexer: indexer, store: store, revision: revision)
                return (report, [readFailure, persistenceFailure].compactMap { $0 })
            }
        } catch {
            nativeLog("[studio] knowledge-graph index skipped (%@): %@",
                  reason, String(describing: error))
            return (nil, ["Studio graph projection \(reason) failed: \(error.localizedDescription)"])
        }
    }


    func impl_studio_recall(turn: Turn, input: StudioRecallArgs, surface: String) async throws -> JSONValue {
        var relationKind: StudioRelationKind?
        if let raw = input.relationKind {
            guard let kind = StudioRelationKind(rawValue: raw) else { return studioRefusal(.unknownRelationKind(raw)) }
            relationKind = kind
        }
        let query = StudioRecallQuery(
            text: nonblankDoorText(input.query),
            title: nonblankDoorText(input.title),
            creator: nonblankDoorText(input.creator),
            medium: nonblankDoorText(input.medium),
            tag: nonblankDoorText(input.tag),
            relationKind: relationKind,
            relatedTo: nonblankDoorText(input.relatedTo),
            limit: turn.reach.rows(input.limit, usual: StudioRecallQuery.defaultLimit, most: StudioRecallQuery.maximumLimit)
        )
        let result = try await studioStore().recall(query)
        let choices = await StudioCanonChoices.journal(turn: turn, surface: surface)
        var spent = 0
        let entries = try turn.reach.told(result.entries, spent: &spent, choices.entry)
        let gaps = result.historyUnreadable
        let answer = try JournalRecall(entries: entries, total: result.matchedCount, hasMore: result.hasMore || entries.count < result.entries.count,
            coverage: gaps.isEmpty ? nil : "partial", historyUnreadable: gaps.isEmpty ? nil : gaps,
            correctionsUnreadable: result.correctionsUnreadable ? true : nil,
            correctionsNote: result.correctionsUnreadable
                ? "journal/amendments.jsonl is damaged — corrections could not be read, so an entry here may already have been corrected in ways not shown"
                : nil, canonUnavailable: choices.failure).answer(status: "ok")
        if turn.doorPreview == nil, !entries.isEmpty, !turn.reach.isCode || input.limit != nil,
           case .success = StudioCanonSeatGate.liveTurnProvenance(turn: turn) {
            await studioStore().noteRecallPulls(titles: entries.map { ($0.work.title, $0.work.creator) })
        }
        return answer
    }
}
