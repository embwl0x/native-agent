import Foundation
import NativeAgentCore
import MindCore
import DeskCore
import SenseCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+ConversationGap.swift` | Find conversation-gap candidates and check provenance |

extension NativeCognitionRuntime {
    nonisolated static func sinceGapItems(
        from: Date,
        to: Date,
        dataRoot: URL
    ) async -> CognitiveCueRead<[String]> {
        async let deskRead = Result { try await SwiftNativeDeskStore(dataRoot: dataRoot).liveState() }
        var items: [String] = []
        var unreadable: [String] = []
        let deskState: DeskState?
        switch await deskRead {
        case .success(let state): deskState = state
        case .failure(let error): deskState = nil; unreadable.append("the Desk (\(error.localizedDescription))")
        }
        let inGap: (Date?) -> Bool = { date in date.map { $0 > from && $0 <= to } ?? false }

        if let state = deskState {
            let done = state.items
                .filter {
                    $0.status == .done && inGap($0.closedAt.flatMap(DeskClock.parseISO)) && isRealTitle($0.title)
                        && Self.deskProvenanceTrusted($0, trusts: { PeerTrust.ownerTrusts($0, dataRoot: dataRoot) })
                }
                .sorted { ($0.closedAt ?? "") > ($1.closedAt ?? "") }
            if let first = done.first {
                items.append("Desk \"\(clipped(first.title, 70))\" done" + (done.count > 1 ? " (+\(done.count - 1) more)" : ""))
            }
        }
        return CognitiveCueRead(items, unreadable: unreadable)
    }

    /// A Desk item speaks for the user only when every step it carries was steered by peers the user trusts.
    nonisolated static func deskProvenanceTrusted(_ item: DeskItem, trusts: (String) -> Bool) -> Bool {
        item.refs.allSatisfy { ref in
            guard case .step(let step) = ref.kind else { return true }
            return (step.peers + step.elevated).allSatisfy(trusts)
        }
    }

    nonisolated static func isRealTitle(_ title: String) -> Bool {
        title.count >= 8
            && title.range(of: #"peer:|[0-9a-f]{8}-[0-9a-f]{4}|\btest\b|delete me"#,
                           options: [.regularExpression, .caseInsensitive]) == nil
    }


    nonisolated static func clipped(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        let cut = flat.prefix(limit - 1)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }
}
