import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ResearchFetchRecord+Paragraphs.swift` | Select and page paragraphs from a retained web read |

extension ResearchFetchRecord {
    public func readJSON(find: String? = nil, around: Int = 1, full: Bool = false) throws -> JSONValue {
        guard (0...3).contains(around), find == nil || find?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw ResearchClientError.malformedResponse("find needs words and around must be from 0 through 3")
        }
        guard case .object(var fields) = toJSON() else { return toJSON() }
        fields["receipt_retention"] = ResearchClient.receiptRetentionFailure(in: retentionDirectory)
        let complete = coverage?.objectValue?["complete"] == .bool(true)
        if full {
            fields["selection"] = .object(["mode": .string("full"), "whole_text_returned": .bool(complete)])
            return .object(fields)
        }
        try Task.checkCancellation()
        var selection: [String: JSONValue]
        let selected: String
        if let find {
            let html = coverage?.objectValue?["extraction_status"] == .string("html_text")
            let paragraphs = text.split(whereSeparator: \.isNewline).filter { line in !html || line.contains { !$0.isWhitespace } }
            let terms = find.split(whereSeparator: \.isWhitespace).map(String.init)
            var matches: [Int] = []
            for index in paragraphs.indices {
                try Task.checkCancellation()
                if terms.allSatisfy({ paragraphs[index].range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
                    matches.append(index)
                }
            }
            let shown = matches.prefix(8)
            var ranges: [ClosedRange<Int>] = []
            for index in shown {
                let range = max(0, index - around)...min(paragraphs.count - 1, index + around)
                if let last = ranges.last, range.lowerBound <= last.upperBound + 1 {
                    ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
                } else { ranges.append(range) }
            }
            let returned = matches.filter { index in ranges.contains { $0.contains(index) } }.count
            selected = ranges.map { text[paragraphs[$0.lowerBound].startIndex..<paragraphs[$0.upperBound].endIndex] }.joined(separator: "\n[…]\n")
            selection = ["mode": .string("passages"), "find": .string(find), "paragraphs_around": .int(Int64(around)),
                "matching_paragraphs": .int(Int64(matches.count)), "returned_match_paragraphs": .int(Int64(returned)),
                "has_more_matches": .bool(matches.count > returned),
                "paragraph_ranges": .array(ranges.map { .object(["start": .int(Int64($0.lowerBound + 1)), "end": .int(Int64($0.upperBound + 1))]) }),
                "note": .string(matches.isEmpty
                    ? """
                        No paragraph in the retained extraction contained every find word. This does not establish absence from bytes or rendered content not \
                        read.
                        """
                    : """
                        Case-insensitive matches containing every find word, in source order, with surrounding paragraphs. At most eight matching paragraphs \
                        are centers; returned_match_paragraphs counts every match the returned ranges hold. Read source_receipt for the \
                        retained source.
                        """)]
        } else {
            selected = text
            let note = complete ? "The whole extracted text." : "This is all the text retained. Complete coverage is unconfirmed."
            selection = ["mode": .string("whole"),
                "note": .string(note + """
                     find selects the matching paragraphs and their surroundings instead. source_receipt names the retained source \
                    without another fetch.
                    """)]
        }
        fields["text"] = .string(selected)
        selection["whole_text_returned"] = .bool(selected == text && complete)
        selection["returned_characters"] = .int(Int64(selected.count))
        fields["selection"] = .object(selection)
        return .object(fields)
    }
}
