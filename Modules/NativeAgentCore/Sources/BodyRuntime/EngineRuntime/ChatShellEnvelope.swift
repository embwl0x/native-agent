import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `ChatShellEnvelope.swift` | Project message provenance and bridge routing metadata |

public enum ChatShellEnvelope {
    public static func isEnvelope(_ content: String, envelope: ChatMessageOriginMetadata?) -> Bool {
        // Recorded envelopes require built-in bridge provenance; rows without envelopes classify by their opening.
        if let envelope {
            guard let agent = envelope.agent, ["codex", "claude", "omp"].contains(agent),
                  envelope.surface == agent + "-bridge" else { return false }
        }
        return DelegatedReplyEnvelope(content).isHistorical
    }

    public static func headline(_ content: String) -> String {
        let decoded = DelegatedReplyEnvelope(content)
        // Completion titles may carry failure or stalls without a status line.
        if let title = decoded.codexTitle, !title.hasPrefix("codex replied to ") {
            return "The connected agent didn't finish"
        }
        let header = decoded.header
        let line = header.split(whereSeparator: \.isNewline)
            .first { $0.lowercased().hasPrefix("duration:") }
            .map { $0.dropFirst("duration:".count).trimmingCharacters(in: .whitespaces) } ?? ""
        let seconds = Int(line.filter(\.isNumber)) ?? 0
        if header.lowercased().hasPrefix("[claude-wake] [notice]") { return "Delivered to Claude" }
        let status = header.split(whereSeparator: \.isNewline)
            .first { $0.lowercased().hasPrefix("status:") }
            .map { $0.dropFirst("status:".count).trimmingCharacters(in: .whitespaces).lowercased() }
        if ["failed", "rejected", "stalled", "cancelled", "canceled"].contains(status ?? "") {
            return "The connected agent didn't finish"
        }
        guard seconds > 0 else { return "The connected agent finished" }
        return seconds < 90 ? "The connected agent finished · under a minute" : "The connected agent finished · \(seconds / 60) min"
    }
}
