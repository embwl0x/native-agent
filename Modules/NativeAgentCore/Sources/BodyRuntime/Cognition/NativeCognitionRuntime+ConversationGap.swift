import Foundation
import NativeAgentCore
import NativeAgentShared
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
        let state: DeskState
        do { state = try await DeskStore(dataRoot: dataRoot).liveState() }
        catch { return CognitiveCueRead([], unreadable: ["the Desk (\(error.localizedDescription))"]) }

        var latest: (title: String, at: Date)?
        var count = 0
        for item in state.items where item.status == .done {
            guard let at = item.closedAt.flatMap(DeskClock.parseISO), at > from, at <= to, isRealTitle(item.title),
                  deskProvenanceTrusted(item, trusts: { PeerTrust.ownerTrusts($0, dataRoot: dataRoot) }) else { continue }
            count += 1
            if let latest, latest.at >= at { continue }
            latest = (item.title, at)
        }
        guard let latest else { return CognitiveCueRead([]) }
        let more = count > 1 ? " (+\(count - 1) more)" : ""
        return CognitiveCueRead(["Desk \"\(clipped(latest.title, 70))\" done" + more])
    }

    nonisolated static func deskProvenanceTrusted(_ item: DeskItem, trusts: (String) -> Bool) -> Bool {
        item.refs.allSatisfy { ref in
            guard case .step(let step) = ref.kind else { return true }
            return (step.peers + step.elevated).allSatisfy(trusts)
        }
    }

    nonisolated static func isRealTitle(_ title: String) -> Bool {
        title.utf8.count >= 8
            && title.range(of: #"peer:|[0-9a-f]{8}-[0-9a-f]{4}"#,
                           options: [.regularExpression, .caseInsensitive]) == nil
    }


    nonisolated static func clipped(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(TextBoundary.words(flat.prefix(limit - 1))) + "…"
    }
}
