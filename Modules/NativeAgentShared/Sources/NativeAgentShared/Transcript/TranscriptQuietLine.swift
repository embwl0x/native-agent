import Foundation
// Blueprint: | `TranscriptQuietLine.swift` | A quiet line that stands under a row or over the first one, and the detail it opens to or the place its press goes to |

public struct TranscriptQuietLine: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public var words: String
    public var detail: String?
    public var apart: Bool?
    public var place: String?

    public init(id: String, words: String, detail: String? = nil, apart: Bool? = nil, place: String? = nil) {
        (self.id, self.words, self.detail, self.apart, self.place) = (id, words, detail, apart, place)
    }

    public var blocks: [TranscriptBlock] {
        let lead: TranscriptBlock.Lead = apart == true ? .message : .detail
        guard let detail else {
            var run = TranscriptRun(text: words)
            run.place = place
            return [TranscriptBlock(id: id, messageID: id, role: "tool", kind: .reply(runs: [run], ink: .quiet),
                                    source: words, lead: lead, foldGroup: nil)]
        }
        return [TranscriptBlock(id: id, messageID: id, role: "tool", kind: .foldHeadline(text: words, failed: false),
                                source: words, lead: lead, foldGroup: nil),
                TranscriptBlock(id: id + "-detail", messageID: id, role: "tool",
                                kind: .foldDetail(text: TranscriptDocument.lineBreaks(detail), failed: false), source: detail, lead: .detail, foldGroup: id)]
    }
}
