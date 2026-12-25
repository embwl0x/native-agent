import NativeAgentCore
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `StudioStore.swift` | The Studio's append-only journal, its archive and amendments, filed consults and recall over them |



public struct StudioStore: Sendable {
    public static let logLabel = "StudioStore"
    private static let journalArchivePrefix = "journal_archive_"

    public let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public var studioRoot: URL {
        dataRoot.appendingPathComponent("studio", isDirectory: true)
    }

    package var journalDirectory: URL { studioRoot.appendingPathComponent("journal", isDirectory: true) }
    public var journalPath: URL { journalDirectory.appendingPathComponent("journal.jsonl") }

    public var consultsDirectory: URL {
        studioRoot.appendingPathComponent("consults", isDirectory: true)
    }

    public func journalArchivePath(now: Date) -> URL {
        journalDirectory.appendingPathComponent("\(Self.journalArchivePrefix)\(NativeTimestampFormat.compactUTC(now)).jsonl")
    }

    public func journalArchivePaths() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: journalDirectory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(Self.journalArchivePrefix) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return [] }
    }

    public func consultPath(id: String) throws -> URL {
        consultsDirectory.appendingPathComponent("\(try Self.validatedIdentifier(id)).json")
    }


    static func validatedIdentifier(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        guard !trimmed.isEmpty,
              trimmed.count <= 128,
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw StudioError.invalidIdentifier(raw)
        }
        return trimmed
    }

    static func newIdentifier(prefix: String, now: Date) -> String {
        let random = UUID().uuidString.lowercased()
            .replacingOccurrences(of: "-", with: "")
            .prefix(8)
        return "\(prefix)_\(NativeTimestampFormat.compactUTC(now))_\(random)"
    }


    @discardableResult
    public func fileConsult(
        artifactRefs: [String],
        description: String?,
        portionAvailable: String?,
        question: String,
        projectContext: String?,
        stage: String?,
        constraints: String?,
        priorDiscussion: String?,
        descriptionOnly: Bool
    ) async throws -> StudioConsult {
        let now = Date()
        let refs = artifactRefs.compactMap(\.trimmedNonEmpty)
        guard let trimmedQuestion = question.trimmedNonEmpty else { throw StudioError.consultQuestionMissing }
        let trimmedDescription = description.trimmedNonEmpty
        if refs.isEmpty {
            guard descriptionOnly else { throw StudioError.consultMissingDescriptionOnlyFlag }
            guard trimmedDescription != nil else {
                throw StudioError.consultHasNothingToJudge
            }
        }
        let consult = StudioConsult(
            id: Self.newIdentifier(prefix: "consult", now: now),
            filedAt: NativeTimestampFormat.sixDigitUTCOffset(now),
            artifactRefs: refs,
            description: trimmedDescription,
            portionAvailable: portionAvailable.trimmedNonEmpty,
            question: trimmedQuestion,
            projectContext: projectContext.trimmedNonEmpty,
            stage: stage.trimmedNonEmpty,
            constraints: constraints.trimmedNonEmpty,
            priorDiscussion: priorDiscussion.trimmedNonEmpty,
            descriptionOnly: descriptionOnly
        )
        try await DurableFiles.writeJSON(consult.toJSON(), to: try consultPath(id: consult.id))
        return consult
    }

    public func readConsult(id: String) async throws -> StudioConsult {
        _ = try Self.validatedIdentifier(id)
        guard let consult = try await consultIfExists(id: id) else {
            throw StudioError.unknownConsult(id)
        }
        return consult
    }

    @concurrent public func consultIfExists(id: String) async throws -> StudioConsult? {
        guard let path = try? consultPath(id: id),
              FileManager.default.fileExists(atPath: path.path) else { return nil }
        let raw = try await DurableFiles.readJSON(path, ifMissing: .null)
        guard let consult = StudioConsult.fromJSON(raw) else {
            throw StudioError.malformedConsult(id)
        }
        return consult
    }


    @discardableResult
    @concurrent public func appendJournalEntry(
        encounteredAt: String?,
        work: StudioWork,
        reception: StudioReception,
        artifactRefs: [String],
        origin: StudioOrigin,
        response: String?,
        stance: StudioStanceValue,
        relations: [StudioRelation],
        tags: [String]
    ) async throws -> StudioJournalEntry {
        let now = Date()
        guard !work.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StudioError.journalWorkTitleMissing
        }
        let trimmedResponse = response.trimmedNonEmpty
        if stance.kind != .abstained, trimmedResponse == nil {
            throw StudioError.journalResponseMissing
        }
        if origin.kind == .consult, (origin.ref ?? "").isEmpty {
            throw StudioError.journalOriginConsultRequiresRef
        }
        if let ref = origin.ref, !ref.isEmpty,
           let consult = try await consultIfExists(id: ref) {
            if consult.descriptionOnly {
                throw StudioError.descriptionOnlyConsultCannotBecomeEncounter(consult.id)
            }
        } else if origin.kind == .consult, let ref = origin.ref {
            throw StudioError.unknownConsult(ref)
        }
        let recordedAt = NativeTimestampFormat.sixDigitUTCOffset(now)
        let encounterStamp: String
        if let encounteredAt, !encounteredAt.isEmpty { encounterStamp = encounteredAt }
        else { encounterStamp = recordedAt }
        let entry = StudioJournalEntry(
            id: Self.newIdentifier(prefix: "entry", now: now),
            encounteredAt: encounterStamp,
            recordedAt: recordedAt,
            work: work,
            reception: reception,
            artifactRefs: artifactRefs.compactMap(\.trimmedNonEmpty),
            origin: origin,
            response: trimmedResponse,
            stance: stance,
            relations: relations,
            tags: tags.compactMap(\.trimmedNonEmpty)
        )
        try await appendPathOwnedJSONL(
            entry.toJSON(),
            to: journalPath,
            logLabel: Self.logLabel,
            durable: true,
            beforePotentialLineCap: { try archiveJournalOverflowIfNeeded($0) }
        )
        return entry
    }

    private func archiveJournalOverflowIfNeeded(_ doomed: [Substring]?) throws {
        guard let doomed else {
            throw PersistenceCoreError.ioFailure(
                "studio journal at \(journalPath.path) is not valid UTF-8 — refusing to trim it")
        }
        guard !doomed.isEmpty else { return }

        let directory = journalPath.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = journalArchivePath(now: Date())
        var payload = Data()
        for line in doomed {
            payload.append(contentsOf: line.utf8)
            payload.append(0x0A)
        }
        try DurableFiles.appendOwnedBytes(payload, to: archive, durable: true)
        nativeLog("%@: journal cap reached — moved %d oldest line(s) to %@ before any trim",
              Self.logLabel, doomed.count, archive.lastPathComponent)
    }

    public func readJournal() async throws -> (entries: [StudioJournalEntry], holes: [String]) {
        let read = try await rawJournalEntries(path: journalPath)
        return (await applyAmendments(read.entries), read.holes)
    }

    @concurrent private func rawJournalEntries(path: URL) async throws -> (entries: [StudioJournalEntry], holes: [String]) {
        let (rows, report) = try await DurableFiles.readJSONLReporting(path)
        let entries = rows.compactMap { StudioJournalEntry.fromJSON($0) }
        let lost = report.malformedLineCount + rows.count - entries.count
        var holes = lost > 0 ? ["\(path.lastPathComponent): \(lost) line(s) could not be read as entries"] : []
        if report.trailingPartialLine { holes.append("\(path.lastPathComponent): its last line is torn (a write that had not landed whole)") }
        return (entries, holes)
    }


    public var journalAmendmentsPath: URL {
        journalDirectory.appendingPathComponent("amendments.jsonl")
    }

    public struct AmendmentsRead: Sendable, Equatable {
        public var amendments: [StudioAmendment]
        public var unreadable: Bool
        public init(amendments: [StudioAmendment], unreadable: Bool) {
            self.amendments = amendments
            self.unreadable = unreadable
        }
    }

    @concurrent public func readAmendmentsReporting() async throws -> AmendmentsRead {
        let (rows, report) = try await DurableFiles.readJSONLReporting(journalAmendmentsPath)
        let amendments = rows.compactMap { StudioAmendment.fromJSON($0) }
        let unreadable = !report.isClean || amendments.count != rows.count
        if unreadable {
            nativeLog("%@: journal/amendments.jsonl is damaged (%d malformed, %d undecodable rows) - entries will read as corrections-unreadable",
                  Self.logLabel, report.malformedLineCount, rows.count - amendments.count)
        }
        return AmendmentsRead(amendments: amendments, unreadable: unreadable)
    }

    @concurrent func applyAmendments(_ entries: [StudioJournalEntry]) async -> [StudioJournalEntry] {
        guard !entries.isEmpty else { return entries }
        let read: AmendmentsRead
        do { read = try await readAmendmentsReporting() }
        catch {
            nativeLog("%@: journal/amendments.jsonl could not be read (%@) - entries will read as corrections-unreadable",
                  Self.logLabel, String(describing: error))
            read = AmendmentsRead(amendments: [], unreadable: true)
        }
        guard !read.amendments.isEmpty || read.unreadable else { return entries }
        let byEntry = Dictionary(grouping: read.amendments, by: \.entryId)
        return entries.map { entry in
            var corrected = entry
            if let found = byEntry[entry.id], !found.isEmpty {
                corrected.amendments = found.sorted { $0.amendedAt < $1.amendedAt }
            }
            corrected.correctionsUnreadable = read.unreadable
            return corrected
        }
    }

    @discardableResult
    @concurrent public func appendJournalAmendment(
        entryId: String,
        reason: String,
        supersedes: String?,
        correction: String
    ) async throws -> (amendment: StudioAmendment, entry: StudioJournalEntry) {
        let now = Date()
        let id = try Self.validatedIdentifier(entryId)
        guard let trimmedReason = reason.trimmedNonEmpty else { throw StudioError.amendmentReasonMissing }
        guard let trimmedCorrection = correction.trimmedNonEmpty else { throw StudioError.amendmentCorrectionMissing }

        let entries = try await journalEntriesIncludingArchive()
        guard let entry = entries.first(where: { $0.id == id }) else {
            throw StudioError.unknownJournalEntry(entryId)
        }
        let passage = supersedes.trimmedNonEmpty
        let range: Range<String.Index>?
        if let passage {
            guard let response = entry.response, !response.isEmpty else { throw StudioError.amendmentEntryHasNoResponse(id) }
            guard let first = response.range(of: passage) else { throw StudioError.amendmentPassageNotFound(passage) }
            guard first == response.range(of: passage, options: .backwards) else { throw StudioError.amendmentPassageNotUnique(passage) }
            range = first
        } else { range = nil }

        let amendment = StudioAmendment(
            id: Self.newIdentifier(prefix: "amend", now: now),
            entryId: id,
            amendedAt: NativeTimestampFormat.sixDigitUTCOffset(now),
            reason: trimmedReason,
            supersedes: passage,
            correction: trimmedCorrection
        )
        try FileManager.default.createDirectory(
            at: journalAmendmentsPath.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return try await DurableFiles.withFileLock(journalAmendmentsPath) {
            let read = try await readAmendmentsReporting()
            guard !read.unreadable else {
                throw PersistenceCoreError.ioFailure("Journal corrections are unreadable; correction was not appended.")
            }
            let existing = read.amendments.filter { $0.entryId == id }
            if let passage, let range, let response = entry.response {
                for correction in existing {
                    guard let taken = correction.supersedes,
                          let takenRange = response.range(of: taken),
                          takenRange.overlaps(range) else { continue }
                    throw StudioError.amendmentPassageOverlaps(
                        passage: passage, existingAmendmentID: correction.id, existingPassage: taken)
                }
            }
            try await DurableFiles.appendJSONLDurable(amendment.toJSON(), to: journalAmendmentsPath)
            var corrected = entry
            corrected.amendments = (existing + [amendment]).sorted { $0.amendedAt < $1.amendedAt }
            return (amendment, corrected)
        }
    }

    @concurrent private func archivedJournalEntries() async -> (entries: [StudioJournalEntry], holes: [String]) {
        let paths: [URL]
        do { paths = try journalArchivePaths() } catch {
            return ([], ["journal archive could not be listed: \(error.localizedDescription)"])
        }
        var out: [StudioJournalEntry] = [], holes: [String] = []
        for path in paths {
            do {
                let read = try await rawJournalEntries(path: path)
                out += read.entries
                holes += read.holes
            } catch {
                holes.append("\(path.lastPathComponent) could not be read: \(error.localizedDescription)")
            }
        }
        return (out, holes)
    }

    public func journalEntriesIncludingArchive() async throws -> [StudioJournalEntry] {
        try await completeJournalHistory(for: "Journal entry lookup")
    }

    public func journalHistory() async throws -> (entries: [StudioJournalEntry], holes: [String]) {
        try await DurableFiles.withFileLock(journalPath) {
            let archive = await self.archivedJournalEntries()
            let hot = try await self.rawJournalEntries(path: self.journalPath)
            let entries = await self.amendedJournal(archive: archive.entries, hot: hot.entries)
            return (entries, archive.holes + hot.holes)
        }
    }

    @concurrent private func amendedJournal(archive: [StudioJournalEntry], hot: [StudioJournalEntry]) async -> [StudioJournalEntry] {
        var seen = Set<String>()
        return await applyAmendments((archive + hot).filter { seen.insert($0.id).inserted })
    }

    private func completeJournalHistory(for claim: String) async throws -> [StudioJournalEntry] {
        let history = try await journalHistory()
        guard history.holes.isEmpty else {
            throw PersistenceCoreError.ioFailure("\(claim) needs the whole journal, and part of it is unreadable: "
                + history.holes.joined(separator: "; "))
        }
        return history.entries
    }

    public func recall(_ query: StudioRecallQuery) async throws -> StudioRecallResult {
        let (entries, holes) = try await journalHistory()
        let locale = Locale(identifier: "en_US_POSIX")
        func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        }
        let title = query.title.map(fold), creator = query.creator.map(fold), medium = query.medium.map(fold)
        let tag = query.tag.map(fold), text = query.text.map(fold)
        func contains(_ haystack: String?, _ needle: String?) -> Bool {
            guard let needle, !needle.isEmpty else { return true }
            guard let haystack else { return false }
            return fold(haystack).contains(needle)
        }
        var bounded: [StudioJournalEntry] = [], count = 0
        for entry in entries.reversed() {
            guard contains(entry.work.title, title) else { continue }
            guard contains(entry.work.creator, creator) else { continue }
            guard contains(entry.work.medium, medium) else { continue }
            if let tag, !tag.isEmpty {
                guard entry.tags.contains(where: { fold($0) == tag }) else { continue }
            }
            if let kind = query.relationKind {
                guard entry.relations.contains(where: { $0.kind == kind }) else { continue }
            }
            if let relatedTo = query.relatedTo, !relatedTo.isEmpty {
                guard entry.relations.contains(where: { $0.entryId == relatedTo }) else { continue }
            }
            if let text, !text.isEmpty {
                let haystack = [
                    entry.id, entry.work.title, entry.work.creator ?? "", entry.work.medium ?? "",
                    entry.response ?? "", entry.stance.reason ?? "",
                    entry.reception.how ?? "", entry.reception.wholeOrPart ?? "",
                    entry.tags.joined(separator: " "),
                    entry.artifactRefs.joined(separator: " "),
                    entry.amendments.map { "\($0.reason) \($0.correction)" }.joined(separator: " "),
                ].joined(separator: " ")
                guard fold(haystack).contains(text) else { continue }
            }
            count += 1
            if bounded.count < query.limit { bounded.append(entry) }
        }
        return StudioRecallResult(entries: bounded, matchedCount: count, hasMore: count > bounded.count,
            correctionsUnreadable: entries.contains(where: \.correctionsUnreadable), historyUnreadable: holes)
    }
}
