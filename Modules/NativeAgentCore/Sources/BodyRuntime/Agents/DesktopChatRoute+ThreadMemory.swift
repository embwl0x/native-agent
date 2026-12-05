import Foundation
import PersistenceCore
// Blueprint: | `DesktopChatRoute+ThreadMemory.swift` | Opening-message identity retained per desktop contact and thread. |

extension DesktopChatRoute {
    /// A title or persona name alone cannot prove chat ownership; require its exact opening message.
    nonisolated static func firsts(peerID: String, dataRoot: URL) throws -> [String: String] {
        let file = firstsFile(peerID: peerID, dataRoot: dataRoot)
        do { return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
    }

    nonisolated private static func firstsFile(peerID: String, dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("agents/desktop-chat-" + peerID + ".json")
    }

    nonisolated static func remember(_ title: String?, replacing thread: String?, first: String?, peerID: String, dataRoot: URL) throws {
        guard let title, let first else { return }
        let file = firstsFile(peerID: peerID, dataRoot: dataRoot)
        var saved = try firsts(peerID: peerID, dataRoot: dataRoot)
        let previous = saved
        if let thread, thread != title { saved[thread] = nil }
        saved[title] = first
        guard saved != previous else { return }
        try SwiftNativePersistenceCore.writeDataAtomicDurable(JSONEncoder().encode(saved), to: file)
    }
}
