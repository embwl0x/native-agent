import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ResearchFetchRecord+Paragraphs.swift` | One scan of an HTTP edition, with shared passages and coverage per question |

extension ResearchFetchRecord {
    private struct Answer {
        var hits = IndexSet()
        var nearest: [Int] = []
        var note = ""
        var returned = 0
        var omitted = 0

        func describe(in fields: inout [String: JSONValue]) {
            guard hits.isEmpty else { return }
            if !nearest.isEmpty { fields["nearest"] = .array(nearest.map { .int(Int64($0)) }) }
            fields["note"] = .string(note)
        }
    }

    private struct Passage {
        let first: Int
        let last: Int
        let bounds: Range<String.Index>
        var questions: Set<Int> = []

        func range(tagged: Bool) -> JSONValue {
            var row: [String: JSONValue] = ["start": .int(Int64(first)), "end": .int(Int64(last))]
            if tagged { row["questions"] = .array(questions.sorted().map { .int(Int64($0 + 1)) }) }
            return .object(row)
        }
    }

    @concurrent package func readJSON(prepare: MeaningSearch.Prepare, find: [String] = [], around: Int = 1,
                                      after: Int = 0, full: Bool = false) async throws -> JSONValue {
        try Task.checkCancellation()
        guard around >= 0, !find.contains(where: { $0.allSatisfy(\.isWhitespace) }) else {
            throw ResearchClientError.malformedResponse("I need words for find and a nonnegative paragraphs_around count.")
        }
        var read = WebPageRead(text: text, url: url, title: title, createdAt: createdAt, coverage: coverage, sourceReceipt: sourceReceipt,
            receiptRetention: ResearchClient.receiptRetentionFailure(in: retentionDirectory))
        let complete = coverage?.objectValue?["complete"] == .bool(true)
        if full {
            read.selection = .object(["mode": .string("full"), "whole_text_returned": .bool(complete)])
            return try read.answer(status: nil, verdict)
        }
        var selection: [String: JSONValue]
        let selected: String
        if find.isEmpty {
            selected = text
            selection = ["mode": .string("whole"), "note": .string(complete
                ? "The whole extracted text."
                : "All retained text. Complete coverage is unconfirmed.")]
        } else {
            let html = coverage?.objectValue?["extraction_status"] == .string("html_text")
            var reading = MeaningSearch.Reading<Int>(find)
            var answers = Array(repeating: Answer(), count: find.count)
            var bounds: [Range<String.Index>] = []
            var start = text.startIndex
            while start < text.endIndex {
                try Task.checkCancellation()
                let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
                let line = text[start..<end]
                start = end == text.endIndex ? end : text.index(after: end)
                guard !line.isEmpty, !html || line.contains(where: { !$0.isWhitespace }) else { continue }
                bounds.append(line.startIndex..<end)
                for i in reading.answers(String(line), at: bounds.count) { answers[i].hits.insert(bounds.count) }
            }
            if after == 0, reading.answered.contains(false) {
                let missing = "No retained paragraph holds all those words."
                var near: [[Int]] = [], note = missing + " nearest holds the closest by meaning, best first."
                do { near = try await reading.closest(prepare) }
                catch is CancellationError { throw CancellationError() }
                catch { note = missing + " I couldn't compare by meaning: " + error.localizedDescription }
                for i in answers.indices where answers[i].hits.isEmpty {
                    answers[i].nearest = near.isEmpty ? [] : near[i]
                    answers[i].note = answers[i].nearest.isEmpty && !near.isEmpty ? missing : note
                }
            }
            var selectedNumbers = IndexSet()
            for answer in answers {
                let later = answer.hits.lazy.filter { $0 > after }.prefix(8)
                for n in later { selectedNumbers.insert(n) }
                for n in answer.nearest { selectedNumbers.insert(n) }
            }
            var included = IndexSet()
            for number in selectedNumbers {
                let first = max(after + 1, number - around)
                let last = number + min(around, bounds.count - number)
                included.insert(integersIn: first...last)
            }
            var passages: [Passage] = []
            for range in included.rangeView {
                let first = range.lowerBound, last = range.upperBound - 1
                let span = bounds[first - 1].lowerBound..<bounds[last - 1].upperBound
                var passage = Passage(first: first, last: last, bounds: span)
                for (i, answer) in answers.enumerated() {
                    if answer.hits.intersects(integersIn: range) || answer.nearest.contains(where: range.contains) {
                        passage.questions.insert(i)
                    }
                }
                passages.append(passage)
            }
            var next: Int?
            for i in answers.indices {
                let hits = answers[i].hits
                answers[i].returned = hits.intersection(included).count
                let omitted = hits.subtracting(included).filter { $0 > after }
                answers[i].omitted = omitted.count
                if let first = omitted.first, let last = included.integerLessThan(first) {
                    next = min(next ?? last, last)
                }
            }
            selected = passages.map { text[$0.bounds] }.joined(separator: "\n[…]\n")
            selection = ["mode": .string("passages"), "paragraphs_around": .int(Int64(around)),
                "total_paragraphs": .int(Int64(bounds.count)),
                "paragraph_ranges": .array(passages.map { $0.range(tagged: find.count > 1) })]
            if let next { selection["next_after"] = .int(Int64(next)) }
            if find.count == 1 {
                selection["find"] = .string(find[0])
                selection["matching_paragraphs"] = .int(Int64(answers[0].hits.count))
                selection["returned_match_paragraphs"] = .int(Int64(answers[0].returned))
                selection["has_more_matches"] = .bool(answers[0].omitted > 0)
                selection["note"] = .string("Paragraphs holding every word, eight at a time plus context. Continue with next_after.")
                answers[0].describe(in: &selection)
            } else {
                selection["questions"] = .array(find.indices.map { i in
                    var row: [String: JSONValue] = ["find": .string(find[i]), "matches": .int(Int64(answers[i].hits.count)),
                        "returned": .int(Int64(answers[i].returned)), "omitted": .int(Int64(answers[i].omitted))]
                    answers[i].describe(in: &row)
                    return .object(row)
                })
                selection["note"] = .string("Ranges tag questions from 1. Eight hits each plus context. Continue with next_after. Unread content is unknown.")
            }
        }
        read.text = selected
        selection["whole_text_returned"] = .bool(selected == text && complete)
        selection["returned_characters"] = .int(Int64(selected.count))
        read.selection = .object(selection)
        return try read.answer(status: nil, verdict)
    }
}
