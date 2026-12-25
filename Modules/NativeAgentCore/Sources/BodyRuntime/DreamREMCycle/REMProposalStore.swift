import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `REMProposalStore.swift` | Store, deduplicate and compact REM proposals, cards and decisions |



public struct REMProposalRow: Codable, Sendable, Equatable {
    public var id: String
    public var targetDoc: String
    public var proposalText: String
    public var evidenceDates: [String]
    public var confidence: Double
    public var createdAt: String
    public var status: String
    public var approvalId: String?
    public var supportingPassages: [REMSupportingPassage]?
    public var livedDates: [String]?
    public var support: REMSupportKind?
    public var whatChanged: String?
    public var replaced: REMReplacement?

    public init(
        id: String,
        targetDoc: String,
        proposalText: String,
        evidenceDates: [String],
        confidence: Double,
        createdAt: String,
        status: String = "pending",
        approvalId: String? = nil,
        supportingPassages: [REMSupportingPassage]? = nil,
        livedDates: [String]? = nil,
        support: REMSupportKind? = nil,
        whatChanged: String? = nil,
        replaced: REMReplacement? = nil
    ) {
        self.replaced = replaced
        self.whatChanged = whatChanged
        self.id = id
        self.targetDoc = targetDoc
        self.proposalText = proposalText
        self.evidenceDates = evidenceDates
        self.confidence = confidence
        self.createdAt = createdAt
        self.status = status
        self.approvalId = approvalId
        self.supportingPassages = supportingPassages
        self.livedDates = livedDates
        self.support = support
    }

    public var supportingExperienceReferences: [String]? {
        let passages = supportingPassages ?? []
        guard !passages.isEmpty, passages.allSatisfy({ $0.claimBound == true }) else { return nil }
        return passages.flatMap(\.sourceRefs).filter {
            $0.hasPrefix("exchange:") || $0.hasPrefix("message:")
        }
    }

    public func supportingExperienceCount(identities: [String: String]) -> Int? {
        supportingExperienceReferences.map { Set($0.compactMap { identities[$0] }).count }
    }

    public var dreamDateCount: Int { Set(evidenceDates).count }
}

public typealias REMApprovalStager = @Sendable (REMProposalRow, Int?) async throws -> String?

public enum REMProposalStoreError: Error, LocalizedError, Equatable {
    case notFound(String)
    case storeUnavailable(String)
    case unsupportedTarget(String)
    case conflict(id: String, status: String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "REM proposal not found: \(id)"
        case .storeUnavailable(let detail):
            return "REM proposal store unavailable: \(detail)"
        case .unsupportedTarget(let target):
            return "REM proposals can only target GROWTH, not \(target)"
        case .conflict(let id, let status):
            return "REM proposal \(id) is already \(status)"
        }
    }
}


public struct REMProposalStore: Sendable {
    public let dataRoot: URL

    static let compactionThreshold = 512
    static let compactionKeepTail = 256

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public var proposalsURL: URL {
        dataRoot.appendingPathComponent("rem_proposals.jsonl")
    }

    public var basePath: URL {
        dataRoot.appendingPathComponent("rem_proposals_base.json")
    }


    public func loadAllChecked() -> (rows: [REMProposalRow], unreadable: [String]) {
        let read = readChecked()
        return (Self.fold(feedRows: read.feed, baseRows: read.base), read.unreadable)
    }

    public func loadAllStrictly() throws -> [REMProposalRow] {
        let read = try readStrictly()
        return Self.fold(feedRows: read.feed, baseRows: read.base)
    }

    private func readChecked() -> (lines: [Data], feed: [REMProposalRow], base: [REMProposalRow], unreadable: [String]) {
        var unreadable: [String] = []
        func read(_ url: URL) -> Data? {
            do { return try Data(contentsOf: url) }
            catch CocoaError.fileReadNoSuchFile { return nil }
            catch { unreadable.append("\(url.lastPathComponent): \(error.localizedDescription)"); return nil }
        }
        let lines = (read(proposalsURL) ?? Data()).split(separator: 0x0A).map { Data($0) }
        let decoder = JSONDecoder()
        let feed = lines.compactMap { try? decoder.decode(REMProposalRow.self, from: $0) }
        if feed.count < lines.count {
            unreadable.append("\(proposalsURL.lastPathComponent): \(lines.count - feed.count) malformed row(s)")
        }
        var base: [REMProposalRow] = []
        if let data = read(basePath) {
            do { base = try JSONDecoder().decode(REMProposalCompactionBase.self, from: data).rows }
            catch { unreadable.append("\(basePath.lastPathComponent): \(error.localizedDescription); feed folded alone") }
        }
        return (lines, feed, base, unreadable)
    }

    private func readStrictly() throws -> (lines: [Data], feed: [REMProposalRow], base: [REMProposalRow], unreadable: [String]) {
        let read = readChecked()
        guard read.unreadable.isEmpty else {
            throw REMProposalStoreError.storeUnavailable(read.unreadable.joined(separator: "; ") + "; bytes were preserved")
        }
        return read
    }

    private static func fold(feedRows: [REMProposalRow], baseRows: [REMProposalRow]) -> [REMProposalRow] {
        guard !baseRows.isEmpty else { return feedRows }
        var byID: [String: REMProposalRow] = [:]
        var order: [String] = []
        for r in baseRows where byID[r.id] == nil { order.append(r.id); byID[r.id] = r }
        for r in feedRows {
            if let existing = byID[r.id],
               existing.status == "approved" || existing.status == "denied",
               r.status == "pending" {
                continue
            }
            if byID[r.id] == nil { order.append(r.id) }
            byID[r.id] = r
        }
        return order.compactMap { byID[$0] }
    }


    public struct AppendReceipt: Sendable, Equatable, Codable {
        public let appended: Int
        public let droppedByTarget: [String: Int]
        public let droppedOverBound: [String: Int]

        public init(
            appended: Int,
            droppedByTarget: [String: Int] = [:],
            droppedOverBound: [String: Int] = [:]
        ) {
            self.appended = appended
            self.droppedByTarget = droppedByTarget
            self.droppedOverBound = droppedOverBound
        }

        public var droppedCount: Int {
            droppedByTarget.values.reduce(0, +) + droppedOverBound.values.reduce(0, +)
        }

        public var droppedLogLine: String? {
            guard !droppedByTarget.isEmpty || !droppedOverBound.isEmpty else { return nil }
            var parts: [String] = []
            if !droppedByTarget.isEmpty {
                let detail = droppedByTarget
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: " ")
                parts.append("by target — \(detail)"
                    + " — "
                    + "only GROWTH proposals are accepted.")
            }
            if !droppedOverBound.isEmpty {
                let detail = droppedOverBound
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: " ")
                parts.append("over bound — \(detail) — \(REMProposalStore.growthPassageBoundSentence)")
            }
            return "REMProposalStore: dropped \(droppedCount) proposal(s) "
                + parts.joined(separator: " ")
        }
    }

    @discardableResult
    public func appendPendingWithReceipt(
        _ proposals: [REMProposalRow]
    ) async throws -> AppendReceipt {
        guard !proposals.isEmpty else { return AppendReceipt(appended: 0) }
        return try await DurableFiles.withFileLock(proposalsURL) {
            let read = try self.readStrictly()
            try await self.compactIfNeededLocked(feedRows: read.feed, baseRows: read.base)
            var seen = Set(read.base.lazy.map(\.id))
            seen.formUnion(read.feed.lazy.map(\.id))
            var buffer = Data()
            var appended = 0
            var droppedByTarget: [String: Int] = [:]
            var droppedOverBound: [String: Int] = [:]
            for p in proposals where !seen.contains(p.id) {
                guard Self.supportsProposalTarget(p.targetDoc) else {
                    droppedByTarget[Self.normalizedTargetDoc(p.targetDoc), default: 0] += 1
                    continue
                }
                if let reason = Self.growthPassageRefusal(p.proposalText) {
                    droppedOverBound[reason, default: 0] += 1
                    continue
                }
                var row = p
                row.targetDoc = Self.normalizedTargetDoc(p.targetDoc)
                row.status = "pending"
                row.approvalId = nil
                buffer.append(try Self.encodeRow(row))
                buffer.append(0x0A)
                seen.insert(p.id)
                appended += 1
            }
            if !buffer.isEmpty {
                try DurableFiles.appendLines(buffer, to: self.proposalsURL)
            }
            let receipt = AppendReceipt(
                appended: appended,
                droppedByTarget: droppedByTarget,
                droppedOverBound: droppedOverBound)
            if let line = receipt.droppedLogLine {
                FileHandle.standardError.write(Data((line + "\n").utf8))
            }
            return receipt
        }
    }


    struct StagingFailure: LocalizedError {
        let staged: Int
        let failures: [String]

        var errorDescription: String? { failures.joined(separator: "; ") }
    }

    @discardableResult
    public func stagePendingApprovals(_ stage: @escaping REMApprovalStager,
        resolver: ConversationHistory.ExperienceResolver? = nil, limit: Int = .max
    ) async throws -> Int {
        let resolver = resolver ?? ConversationHistory.ExperienceResolver(dataRoot: dataRoot)
        let staged = try await DurableFiles.withFileLock(proposalsURL) { () -> Int in
            let read = try self.readStrictly()
            var lines = read.lines
            let chosen = Array(read.feed.enumerated().lazy.filter { _, row in
                row.status == "pending" && row.approvalId == nil && Self.supportsProposalTarget(row.targetDoc)
            }.prefix(max(0, limit)))
            guard !chosen.isEmpty else { return 0 }
            let references = Set(chosen.flatMap { $0.element.supportingExperienceReferences ?? [] })
            let support = try await resolver.outcomes(for: Array(references), includingSourceRows: false)
            var staged = 0
            var failures: [String] = []
            var stopped: CancellationError?
            for (i, row) in chosen {
                do {
                    try Task.checkCancellation()
                    if let unread = row.supportingExperienceReferences?.lazy.compactMap({ support.unread[$0] }).first { throw unread }
                    guard let approvalId = try await stage(row, row.supportingExperienceCount(identities: support.identities)) else { continue }
                    var stamped = row
                    stamped.approvalId = approvalId
                    lines[i] = try Self.encodeRow(stamped)
                    staged += 1
                } catch let stop as CancellationError {
                    stopped = stop
                    break
                } catch {
                    failures.append("\(row.id): \(error.localizedDescription)")
                }
            }
            if staged > 0 {
                let stampedLines = lines
                try await settle { try Self.writeLines(stampedLines, to: self.proposalsURL) }
            }
            if let stopped { throw stopped }
            if !failures.isEmpty { throw StagingFailure(staged: staged, failures: failures) }
            return staged
        }
        try Task.checkCancellation()
        return staged
    }

    public func clearApprovalStamp(proposalId: String) async throws {
        try await DurableFiles.withFileLock(proposalsURL) {
            let read = try self.readStrictly()
            var lines = read.lines
            for (i, original) in read.feed.enumerated() where original.id == proposalId {
                var row = original
                row.approvalId = nil
                lines[i] = try Self.encodeRow(row)
                try Self.writeLines(lines, to: self.proposalsURL)
                return
            }
            throw REMProposalStoreError.notFound(proposalId)
        }
    }


    public struct LessonApplication: Sendable {
        public let row: REMProposalRow
        public let growthAppended: Bool
        public let stale: Bool
    }

    public func applyApprovedLesson(proposalId: String, expectedProposalText: String,
                                    context: MemoryWriteContext) async throws -> LessonApplication {
        try await DurableFiles.withFileLock(proposalsURL.appendingPathExtension("application")) {
            guard let row = try self.loadAllStrictly().first(where: { $0.id == proposalId }) else {
                throw REMProposalStoreError.notFound(proposalId)
            }
            guard row.status == "pending" || row.status == "approved" else {
                throw REMProposalStoreError.conflict(id: proposalId, status: row.status)
            }
            guard !expectedProposalText.isEmpty, row.proposalText == expectedProposalText else {
                throw NSError(domain: "REMProposalApprove", code: 409, userInfo: [
                    NSLocalizedDescriptionKey: """
                        The canonical lesson no longer matches the text reviewed on this approval. Review the changed proposal before applying it.
                        """
                ])
            }
            let graduating = (row.support == .standing ? row.supportingPassages ?? [] : []).flatMap { passage in
                passage.sourceRefs.filter { $0.hasPrefix("memory:") }
                    .map { (id: String($0.dropFirst("memory:".count)), quote: passage.quote) }
            }
            let storage = try await MemoryStore.resolvedStorage(dataRoot: self.dataRoot)
            let mind = try await MemoryStore.selfStorage(dataRoot: self.dataRoot)
            let appended = try await { () async throws -> Bool? in
                guard let growth = try await mind.selfText(document: "GROWTH") else {
                    throw REMConsolidator.growthMissing
                }
                let landed = REMGrowthWriter.containsEntryParagraph(growth, row.proposalText.trimmingCharacters(in: .whitespacesAndNewlines))
                for item in graduating {
                    let memory = try await storage.memory(id: item.id)
                    let eligible = memory.map { $0.status == "active" && MemoryLifecycle.isRecallEligible($0.lifecycle) } == true
                    let graduated = landed && memory?.lifecycle == MemoryLifecycle.graduated
                    guard let memory, memory.content == item.quote, eligible || graduated else {
                        if landed || row.status == "approved" {
                            throw NSError(domain: "REMProposalApprove", code: 409, userInfo: [
                                NSLocalizedDescriptionKey: """
                                    Lesson \(proposalId) has application evidence but source memory \(item.id) no longer matches. Preserve the lesson and repair \
                                    its graduation before settling.
                                    """
                            ])
                        }
                        return nil
                    }
                }
                return try await REMGrowthWriter.appendApprovedLesson(
                    dataRoot: self.dataRoot, proposalId: row.id, proposalText: row.proposalText,
                    absentRefusal: row.status == "approved" ? NSError(domain: "REMProposalApprove", code: 409, userInfo: [
                        NSLocalizedDescriptionKey: "Approved lesson \(proposalId) is absent from GROWTH; review GROWTH before receipt repair."
                    ]) : nil)
            }()
            guard let appended else {
                let denied = try await self.applyDenial(proposalId: proposalId, reason: "stale", tombstone: false)
                return LessonApplication(row: denied, growthAppended: false, stale: true)
            }
            for item in graduating {
                try await MemoryStore.resolvedOwner(dataRoot: self.dataRoot).graduateMemory(
                    id: item.id, reviewedContent: item.quote, context: context)
            }
            let approved = try await self.applyApproval(proposalId: proposalId)
            return LessonApplication(row: approved, growthAppended: appended, stale: false)
        }
    }

    @discardableResult
    public func applyApproval(proposalId: String) async throws -> REMProposalRow {
        let row = try await setStatus(
            proposalId: proposalId,
            to: "approved",
            requireSupportedTarget: true
        )
        try await REMConsolidator.emitREMPinsIndex(dataRoot: dataRoot)
        return row
    }

    @discardableResult
    public func applyDenial(proposalId: String, reason: String, tombstone: Bool = true) async throws -> REMProposalRow {
        guard let current = try loadAllStrictly().first(where: { $0.id == proposalId }) else {
            throw REMProposalStoreError.notFound(proposalId)
        }
        if current.status == "denied" { return current }
        guard current.status == "pending" else {
            throw REMProposalStoreError.conflict(id: proposalId, status: current.status)
        }
        if tombstone {
            try await REMTombstoneStore(dataRoot: dataRoot).record(current, reason: reason)
        }
        let row = try await setStatus(proposalId: proposalId, to: "denied")
        try await REMConsolidator.emitREMPinsIndex(dataRoot: dataRoot)
        return row
    }

    private func setStatus(
        proposalId: String,
        to newStatus: String,
        requireSupportedTarget: Bool = false
    ) async throws -> REMProposalRow {
        try await DurableFiles.withFileLock(proposalsURL) {
            var read = try self.readStrictly()
            if let baseRow = read.base.first(where: { $0.id == proposalId }) {
                if baseRow.status == newStatus { return baseRow }
                throw REMProposalStoreError.conflict(id: proposalId, status: baseRow.status)
            }
            guard let i = read.feed.firstIndex(where: { $0.id == proposalId }) else {
                throw REMProposalStoreError.notFound(proposalId)
            }
            var row = read.feed[i]
            if row.status == newStatus { return row }
            if requireSupportedTarget, !Self.supportsProposalTarget(row.targetDoc) {
                throw REMProposalStoreError.unsupportedTarget(row.targetDoc)
            }
            guard row.status == "pending" else {
                throw REMProposalStoreError.conflict(id: proposalId, status: row.status)
            }
            row.status = newStatus
            read.feed[i] = row
            read.lines[i] = try Self.encodeRow(row)
            try Self.writeLines(read.lines, to: self.proposalsURL)
            try await self.compactIfNeededLocked(feedRows: read.feed, baseRows: read.base)
            return row
        }
    }

    private func compactIfNeededLocked(feedRows: [REMProposalRow], baseRows: [REMProposalRow]) async throws {
        guard feedRows.count >= Self.compactionThreshold else { return }
        let keepSuffixIDs = Set(feedRows.suffix(Self.compactionKeepTail).map(\.id))
        var toBase: [REMProposalRow] = []
        var keepInFeed: [REMProposalRow] = []
        for row in feedRows {
            let terminal = row.status == "approved" || row.status == "denied"
            if terminal, !keepSuffixIDs.contains(row.id) {
                toBase.append(row)
            } else {
                keepInFeed.append(row)
            }
        }
        guard !toBase.isEmpty else { return }
        let mergedBase = Self.fold(feedRows: toBase, baseRows: baseRows)
        let base = REMProposalCompactionBase(rows: mergedBase)
        try await SnapshotTailOpLog.commitCompaction(
            baseJSON: try base.toJSON(compactedAt: NativeTimestampFormat.plainZulu(Date())),
            tailRows: try keepInFeed.map { try JSONValue.fromEncodable($0) },
            basePath: basePath,
            opsPath: proposalsURL
        )
    }


    public static func normalizedTargetDoc(_ targetDoc: String) -> String {
        let upper = targetDoc
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        if upper == "GROWTH" || upper == "GROWTH.MD" { return "GROWTH.md" }
        if upper == "SOUL" || upper == "SOUL.MD" { return "SOUL.md" }
        if upper == "VOICE" || upper == "VOICE.MD" { return "VOICE.md" }
        return targetDoc
    }

    public static func supportsProposalTarget(_ targetDoc: String) -> Bool {
        normalizedTargetDoc(targetDoc) == "GROWTH.md"
    }


    public static let growthPassageScalarCap = 240

    public static let growthPassageBoundSentence =
        "one line, under \(growthPassageScalarCap) characters, a reference over a description"

    public static func growthPassageRefusal(_ text: String) -> String? {
        if text.contains(where: { $0.isNewline }) { return "multi-line" }
        if text.unicodeScalars.count > growthPassageScalarCap {
            return "over \(growthPassageScalarCap) characters"
        }
        return nil
    }

    private static func encodeRow(_ row: REMProposalRow) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(row)
    }

    private static func writeLines(_ lines: [Data], to url: URL) throws {
        var body = Data()
        for line in lines {
            body.append(line)
            body.append(0x0A)
        }
        try DurableFiles.writeDataAtomicDurable(body, to: url)
    }
}

struct REMProposalCompactionBase: Sendable, Equatable {
    let rows: [REMProposalRow]

    func toJSON(compactedAt: String) throws -> JSONValue {
        .object([
            "version": .int(1),
            "compactedAt": .string(compactedAt),
            "compactedCount": .int(Int64(rows.count)),
            "rows": try JSONValue.fromEncodable(rows),
        ])
    }
}

extension REMProposalCompactionBase: Decodable {
    private enum CodingKeys: String, CodingKey { case rows }

    init(from decoder: any Decoder) throws {
        var container: any UnkeyedDecodingContainer
        do {
            container = try decoder.container(keyedBy: CodingKeys.self).nestedUnkeyedContainer(forKey: .rows)
        } catch {
            throw PersistenceCoreError.ioFailure("REM proposal base has an invalid shape")
        }
        var rows: [REMProposalRow] = []
        do {
            while !container.isAtEnd {
                rows.append(try container.decode(REMProposalRow.self))
            }
        } catch {
            throw PersistenceCoreError.ioFailure("REM proposal base has an invalid row")
        }
        self.init(rows: rows)
    }
}
