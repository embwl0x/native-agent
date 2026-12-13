import Foundation
import CryptoKit
import MindCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `REMConsolidator+GrowthEviction.swift` | `REMConsolidator`: `runGrowthEviction` |

extension REMConsolidator {

    func runGrowthEviction(proposalRows: [REMProposalRow]? = nil) async throws -> Int {
        let proposalRows = try proposalRows ?? REMProposalStore(dataRoot: dataRoot).loadAllStrictly()
        let growth = personaRoot.appendingPathComponent("GROWTH.md")
        guard FileManager.default.fileExists(atPath: growth.path) else { return 0 }

        let planned = Self.evictionRange(
            in: try String(contentsOf: growth, encoding: .utf8), proposalRows: proposalRows
        )
        let distilled: Result<(slice: String, node: KGNode), Error>?
        if let planned {
            do { distilled = .success((planned.slice, try await distillToKGNode(planned.slice))) }
            catch { distilled = .failure(error) }
        } else { distilled = nil }
        return try await DurableFiles.withFileLock(growth) {
            try await self.evictGrowthUnderLock(growth: growth, proposalRows: proposalRows, distilled: distilled)
        }
    }

    private static func evictionRange(
        in body: String, proposalRows: [REMProposalRow]
    ) -> (range: Range<String.Index>, slice: String)? {
        let approvedRows = proposalRows
            .filter { $0.status == "approved" && REMProposalStore.supportsProposalTarget($0.targetDoc) }
        let lessons = Set(approvedRows.map { $0.proposalText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.flatMap { REMGrowthWriter.entryParagraphRanges(body, $0) })
            .sorted { $0.lowerBound == $1.lowerBound ? $0.upperBound > $1.upperBound : $0.lowerBound < $1.lowerBound }
        guard lessons.map({ String(body[$0]) }).joined().count > REMConstants._REM_APPROVED_GROWTH_CHAR_CAP else { return nil }
        guard var range = lessons.first else { return nil }
        for next in lessons.dropFirst() {
            if body[range].count >= REMConstants._REM_GROWTH_EVICT_CHARS { break }
            guard next.lowerBound >= range.upperBound else { continue }
            guard body[range.upperBound..<next.lowerBound].allSatisfy(\.isWhitespace) else { break }
            range = range.lowerBound..<next.upperBound
        }
        return (range, String(body[range]))
    }

    private func evictGrowthUnderLock(
        growth: URL, proposalRows: [REMProposalRow], distilled: Result<(slice: String, node: KGNode), Error>?
    ) async throws -> Int {
        let body = try String(contentsOf: growth, encoding: .utf8)
        try await REMGrowthEvictionHistory.reconcilePending(
            growthBody: body,
            dataRoot: dataRoot,
            kgNodeExists: { [dataRoot] id in
                try await Self.growthDistillationNodeExists(id: id, dataRoot: dataRoot)
            }
        )
        guard let planned = Self.evictionRange(in: body, proposalRows: proposalRows),
              let distilled = try distilled?.get(), planned.slice == distilled.slice else { return 0 }
        let evictedSlice = planned.slice
        let evictableStart = planned.range.lowerBound, cursor = planned.range.upperBound
        let approvedRows = proposalRows
            .filter { $0.status == "approved" && REMProposalStore.supportsProposalTarget($0.targetDoc) }
        let kgNode = distilled.node
        let historyRecord = REMGrowthEvictionRecord(
            id: kgNode.id,
            evictedAt: kgNode.createdAt,
            summary: kgNode.summary,
            passage: evictedSlice,
            sourceLines: kgNode.sourceLines,
            proposalRefs: Self.proposalRefs(in: evictedSlice, rows: approvedRows),
            state: .pending
        )
        try await REMGrowthEvictionHistory.append(historyRecord, dataRoot: dataRoot)
        try Task.checkCancellation()
        try await appendKGNode(kgNode)

        var rebuilt = String(body[..<evictableStart])
        rebuilt += String(body[cursor...])
        try DurableFiles.writeDataAtomicDurable(Data(rebuilt.utf8), to: growth)
        var committed = historyRecord
        committed.state = .committed
        try await REMGrowthEvictionHistory.append(committed, dataRoot: dataRoot)
        return evictedSlice.count
    }

    private struct KGNode: Codable {
        let id: String
        let summary: String
        let sourceLines: Int
        let createdAt: String
    }

    fileprivate static func proposalRefs(
        in slice: String,
        rows: [REMProposalRow]
    ) -> [REMGrowthEvictionProposalRef] {
        rows.compactMap { row in
            let text = row.proposalText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, slice.contains(text) else { return nil }
            return REMGrowthEvictionProposalRef(
                proposalId: row.id,
                targetDoc: row.targetDoc,
                createdAt: row.createdAt,
                approvalId: row.approvalId,
                evidenceDates: row.evidenceDates
            )
        }
    }

    private func distillToKGNode(_ text: String) async throws -> KGNode {
        let prompt = try completionPolicy("growth-compression", section: "prompt", arguments: [text])
        let raw = try await llm.complete(
            prompt: prompt, system: try completionPolicy("growth-compression", section: "system"),
            model: nil, tools: nil, call: LLMCall(turn: nil, surface: "rem", purpose: "rem")
        )
        let summary = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw NSError(
                domain: "REMConsolidator",
                code: -210,
                userInfo: [NSLocalizedDescriptionKey:
                    "GROWTH distillation returned an empty summary; refusing to "
                    + "evict the source slice."]
            )
        }
        let id = Self.growthDistillationID(text)
        return KGNode(
            id: id,
            summary: String(summary.prefix(400)) + "\n\n" + REMGrowthEvictionHistory.pointer(id: id),
            sourceLines: text.split(separator: "\n").count,
            createdAt: NativeTimestampFormat.plainZulu(clock())
        )
    }

    private static func growthDistillationID(_ source: String) -> String {
        let digest = SHA256.hash(data: Data(source.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "growth_\(digest)"
    }

    fileprivate static func growthDistillationNodeExists(id: String, dataRoot: URL) async throws -> Bool {
        let sqliteURL = dataRoot
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent("memory.sqlite")
        let indexer = try KnowledgeGraphIndexer(memorySQLitePath: sqliteURL)
        return try await indexer.growthDistillationExists(id: id)
    }

    private func appendKGNode(_ node: KGNode) async throws {
        let kgDir = dataRoot.appendingPathComponent("memory", isDirectory: true)
        let indexer = try KnowledgeGraphIndexer(
            memorySQLitePath: kgDir.appendingPathComponent("memory.sqlite")
        )
        try await indexer.upsertGrowthDistillation(
            id: node.id,
            summary: node.summary,
            sourceLines: node.sourceLines,
            createdAt: node.createdAt
        )
    }
}
