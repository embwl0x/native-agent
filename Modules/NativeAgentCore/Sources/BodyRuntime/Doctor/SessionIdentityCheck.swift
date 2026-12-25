import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `SessionIdentityCheck.swift` | `SessionIdentityCheck.run`: session mint-site counts and source/row disagreement diagnostics |

public struct SessionIdentityCheck: DoctorCheck {
    public let id: String = "session_identity"
    public let title: String = "Chat Session Identity"

    let root: URL
    private let maximumNamedSessions = 5

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let sessionsPath = DataRootPaths.chatSessionIndex(in: root)
        let checked: [String: ChatHistoryIndex.Integrity]
        do {
            let hasTranscripts = FileManager.default.fileExists(atPath: DataRootPaths.chatDirectory(in: root).appendingPathComponent("messages").path)
            let transcripts = try hasTranscripts ? ChatMessagesIntegrityCheck.transcripts(in: root) : []
            let held = try await ChatHistoryIndex.shared(dataRoot: root).integrity(of: transcripts)
            checked = Dictionary(held.map { ($0.standardizedFileURL.path, $1) }, uniquingKeysWith: { first, _ in first })
        } catch {
            return .unread(source: "chat/index/history.sqlite", id: id, title: title,
                           detail: "The transcripts could not be read through the history index: \(error.localizedDescription)")
        }
        let report = SessionIdentityLedger.flappingReport(dataRoot: root) { path in checked[path].map { ($0.stamp, $0.identity) } }
        let tally = await SessionIdentityLedger.mintTally(dataRoot: root, now: Date())
        if tally.readIssue != nil || tally.unreadable > 0 {
            let cause = tally.readIssue.map { "the record could not be read: \($0)" }
                ?? "\(tally.unreadable) session.identity detail(s) no longer decode"
            return CheckResult(source: "experiences/experiences.sqlite",
                id: id, title: title, status: "fail",
                detail: "Session minting could not be measured because \(cause).",
                harm: "Session creation history cannot be checked from the saved turns.")
        }

        if report.indexStatus == .absent {
            return CheckResult(source: "chat/sessions.json",
                id: id, title: title, status: "ok",
                detail: "No chat session index yet.",
                repair: nil
            )
        }

        if report.indexStatus == .unreadable {
            return CheckResult(source: "chat/sessions.json",
                id: id, title: title, status: "fail",
                detail: "chat/sessions.json is unreadable or malformed, so session identity cannot be measured.",
                harm: "Saved conversations cannot be reliably identified or reopened.",
                human_action: ToolFailureError.fileRepairInstruction(sessionsPath,
                    shape: "This is a JSON array of saved chat session objects, each with its original nonempty id and saved metadata."))
        }

        var parts: [String] = ["\(report.hotSessionCount) hot session(s)"]

        if tally.totalMinted > 0 {
            let breakdown = tally.mintedByMintSite
                .sorted { lhs, rhs in
                    lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
                }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
            parts.append("\(tally.totalMinted) minted in 24h (\(breakdown))")
        } else if tally.totalRows > 0 {
            parts.append("0 minted in 24h across \(tally.totalRows) identity row(s)")
        } else {
            parts.append("no session.identity details recorded in 24h, so minting is UNMEASURED")
        }

        parts.append("\(report.mixedSourceSessionCount) mixed-source transcript(s)")
        if report.continuedElsewhereSessionCount > 0 {
            parts.append(
                "\(report.continuedElsewhereSessionCount) session(s) continued mostly"
                    + " on a surface other than the one they started on"
            )
        }

        var status = "ok"
        if report.disagreeingSessionCount > 0 {
            status = "warn"
            let named = report.disagreeingSessionIds
                .prefix(maximumNamedSessions)
                .joined(separator: ", ")
            let overflow = report.disagreeingSessionCount - min(
                maximumNamedSessions,
                report.disagreeingSessionCount
            )
            parts.append(
                "\(report.disagreeingSessionCount) session(s) whose index source disagrees"
                    + " with their own creation row (\(named)"
                    + (overflow > 0 ? ", +\(overflow) more" : "")
                    + ")"
            )
        } else if report.unreadableSessionCount == 0 {
            parts.append("0 source disagreements")
        }

        if report.creationUnmeasuredSessionCount > 0 {
            parts.append(
                "\(report.creationUnmeasuredSessionCount) session(s) whose creation row was"
                    + " compacted away, so their creation surface is UNMEASURED and"
                    + " was judged for nothing"
            )
        }
        if report.unreadableSessionCount > 0 {
            parts.append(
                "\(report.unreadableSessionCount) transcript(s) UNREAD (missing, damaged, empty,"
                    + " changed, unavailable, or over the scan budget) and therefore unjudged"
            )
            if status == "ok" { status = "unread" }
        } else {
            parts.append("0 unread transcripts")
        }

        return CheckResult(source: "chat/sessions.json",
            id: id, title: title, status: status,
            detail: parts.joined(separator: "; ") + ".",
            harm: status == "warn" ? "Conversation messages cannot be reliably matched to their saved session and surface." : nil,
            human_action: status == "unread" ? "Open the conversations that will not load, then press Run checks in Diagnostics." : nil,
            owner: status == "warn" ? .builder : nil
        )
    }
}
