import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `REMGrowthWriter.swift` | Write approved Growth passages under the owner lock |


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
        personaRoot: URL,
        proposalText: String
    ) async throws -> Bool {
        let text = proposalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw InvalidLesson(reason: "empty lesson") }
        if let reason = REMProposalStore.growthPassageRefusal(text) {
            throw InvalidLesson(reason: reason)
        }
        let growth = personaRoot.appendingPathComponent("GROWTH.md")
        return try await DurableFiles.withFileLock(growth) {
            let body: String
            do {
                body = try PersonaEngine.readPersonaDocument(at: growth)
            } catch {
                throw PersonaEngineError.rootUnreadable(
                    reason: "cannot read \(growth.path): \(error.localizedDescription). Repair or restore this document before continuing."
                )
            }
            if containsEntryParagraph(body, text) { return false }
            let entry = "\n\(text)\n"
            let rebuilt = body.hasSuffix("\n") ? body + entry : body + "\n" + entry
            try DurableFiles.writeDataAtomicDurable(Data(rebuilt.utf8), to: growth)
            return true
        }
    }
}
