import Foundation
import MindCore
// Blueprint: | `REMGrowthWriter.swift` | An approved lesson enters GROWTH in mind as its own part, authored by the lesson |


public enum REMGrowthWriter {

    public struct InvalidLesson: Error, LocalizedError {
        public let reason: String
        public var errorDescription: String? {
            "REM growth lesson refused: \(reason)"
        }
    }

    public static func containsEntryParagraph(_ body: String, _ text: String) -> Bool {
        !entryParagraphRanges(body, text).isEmpty
    }

    static func entryParagraphRanges(_ body: String, _ text: String) -> [Range<String.Index>] {
        if text.isEmpty {
            return (Array(body.indices) + [body.endIndex]).filter {
                ($0 == body.startIndex || body[body.index(before: $0)] == "\n") && ($0 == body.endIndex || body[$0] == "\n")
            }.map { $0..<$0 }
        }
        var ranges: [Range<String.Index>] = []
        var searchFrom = body.startIndex
        while let range = body.range(of: text, range: searchFrom..<body.endIndex) {
            if (range.lowerBound == body.startIndex || body[body.index(before: range.lowerBound)] == "\n"),
               (range.upperBound == body.endIndex || body[range.upperBound] == "\n") { ranges.append(range) }
            searchFrom = body.index(after: range.lowerBound)
        }
        return ranges
    }

    @discardableResult
    public static func appendApprovedLesson(
        dataRoot: URL,
        proposalId: String,
        proposalText: String,
        absentRefusal: (any Error)? = nil
    ) async throws -> Bool {
        let text = proposalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw InvalidLesson(reason: "empty lesson") }
        if let reason = REMProposalStore.growthPassageRefusal(text) {
            throw InvalidLesson(reason: reason)
        }
        let mind = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        return try await mind.changeSelf(
            document: "GROWTH", by: .lesson, origin: proposalId, reason: "rem_lesson_approved"
        ) { current in
            guard let body = current else { throw REMConsolidator.growthMissing }
            if Self.containsEntryParagraph(body, text) { return body }
            if let absentRefusal { throw absentRefusal }
            let entry = "\n\(text)\n"
            return body.hasSuffix("\n") ? body + entry : body + "\n" + entry
        }.changed
    }
}
