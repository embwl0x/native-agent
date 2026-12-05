import Foundation
import NativeAgentCore
// Blueprint: | `DelegatedReplyEnvelope.swift` | Delegated reply marking, parsing and transcript projection |

/// Syntax shared by delegated-reply presentation and search. Callers decide whether recorded provenance admits interpreting a row as an envelope.
public struct DelegatedReplyEnvelope: Sendable {
    public let text: String
    public let header: Substring
    public let reply: String
    public let codexTitle: String?
    private let marked: Bool

    public init(_ content: String) {
        let text = BridgeRoutingPrefix.stripping(content)
        self.text = text
        let rows = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        let notice = "this is an asynchronous completion event for work you delegated."
        let title = rows.first.map { String($0).lowercased() } ?? ""
        let codex = rows.count == 3 && rows[1].isEmpty
            && rows[2].prefix(notice.count).lowercased() == notice && text.contains("\nCodex result:\n")
            && ["codex replied to ", "codex wakeup failed", "codex turn stalled", "codex wakeup produced no reply"].contains(where: title.hasPrefix)
        codexTitle = codex ? title : nil
        let markers = ["--- OMP's reply ---"]
        let marker = markers.compactMap { text.range(of: $0) }.min(by: { $0.lowerBound < $1.lowerBound })
        let codexResult = text.range(of: "\nCodex result:\n")
        let start = codex ? codexResult : marker
        marked = start != nil
        header = text[..<([marker?.lowerBound, codexResult?.lowerBound].compactMap { $0 }.min() ?? text.endIndex)]
        var body = start.map { String(text[$0.upperBound...]) } ?? content
        if codex {
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasSuffix(" to ask whether Codex finished."),
               let footer = body.range(of: "\n\nNow give ", options: .backwards) {
                body = String(body[..<footer.lowerBound])
            }
        } else if let end = body.range(of: "--- end reply ---") {
            body = String(body[..<end.lowerBound])
        }
        reply = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isHistorical: Bool {
        let head = text.prefix(400).lowercased()
        return head.hasPrefix("originating message id:") || head.hasPrefix("[omp-wake]")
            || codexTitle != nil
    }

    public var searchText: String {
        if marked { return reply }
        let head = text.prefix(400).lowercased()
        guard head.contains("automated completion event") || head.hasPrefix("originating message id:")
            || head.hasPrefix("[omp-wake]") else { return text }
        let keys = ["originating message id:", "topic:", "priority:", "status:", "duration:"]
        return text.split(separator: "\n", omittingEmptySubsequences: false).drop { line in
            let lowered = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lowered.isEmpty || lowered.contains("automated completion event")
                || keys.contains(where: lowered.hasPrefix)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
