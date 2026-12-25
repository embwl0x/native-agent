import Foundation
import PersistenceCore
// Blueprint: | `DesktopChatRoute+ThreadMemory.swift` | Opening-message identity retained per desktop contact and thread. |

extension DesktopChatRoute {
    nonisolated private static func openings(peerID: String, dataRoot: URL) -> Kept<[String: String]> {
        .at(dataRoot.appendingPathComponent("agents/desktop-chat-" + peerID + ".json"), empty: [:], form: .json())
    }

    nonisolated static func firsts(peerID: String, dataRoot: URL) throws -> [String: String] {
        try openings(peerID: peerID, dataRoot: dataRoot).read()
    }

    nonisolated static func remember(_ title: String?, replacing thread: String?, first: String?, peerID: String, dataRoot: URL) throws {
        guard let title, let first else { return }
        try openings(peerID: peerID, dataRoot: dataRoot).edit { saved in
            if let thread, thread != title { saved[thread] = nil }
            saved[title] = first
        }
    }
}
