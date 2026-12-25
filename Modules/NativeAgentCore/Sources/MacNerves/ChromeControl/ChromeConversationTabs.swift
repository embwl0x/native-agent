import Foundation
import Synchronization
import PersistenceCore
import NativeAgentCore
// Blueprint: | `ChromeConversationTabs.swift` | `ChromeConversationTabs`; the one owner of each conversation's current Chrome tab, saved in chrome/conversation-tabs.json |

public final class ChromeConversationTabs: Sendable {
    private struct State {
        var tabs: [String: Int64] = [:]
        var storageError: String?
    }

    private static let owners = Mutex<[String: ChromeConversationTabs]>([:])
    private let url: URL
    private let state: Mutex<State>

    public static func of(_ dataRoot: URL) -> ChromeConversationTabs {
        owners.withLock { owners in
            let key = dataRoot.standardizedFileURL.path
            if let held = owners[key] { return held }
            let owner = ChromeConversationTabs(url: dataRoot.appendingPathComponent("chrome/conversation-tabs.json"))
            owners[key] = owner
            return owner
        }
    }

    private init(url: URL) {
        self.url = url
        var restored = State()
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let saved = try JSONDecoder().decode([String: Int64].self, from: Data(contentsOf: url))
                restored.tabs = saved.filter { NativeAgentChatSessionID.isSafePathComponent($0.key) && $0.value >= 0 }
            } catch { restored.storageError = "Chrome conversation tab IDs could not be read: \(error.localizedDescription)" }
        }
        state = Mutex(restored)
    }

    public func current(_ session: String?) -> Int64? {
        guard let session else { return nil }
        return state.withLock { $0.tabs[session] }
    }

    var storageError: String? { state.withLock { $0.storageError } }

    func select(_ tab: Int64, session: String) {
        guard NativeAgentChatSessionID.isSafePathComponent(session) else { return }
        state.withLock { state in
            guard state.tabs[session] != tab || state.storageError != nil else { return }
            state.tabs[session] = tab
            save(&state)
        }
    }

    func forget(_ tab: Int64) {
        forget { $0 == tab }
    }

    func forget(where removed: (Int64) -> Bool) {
        state.withLock { state in
            guard state.tabs.values.contains(where: removed) else { return }
            state.tabs = state.tabs.filter { !removed($0.value) }
            save(&state)
        }
    }

    private func save(_ state: inout State) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DurableFiles.writeDataAtomicDurable(try JSONEncoder().encode(state.tabs), to: url)
            state.storageError = nil
        } catch { state.storageError = "Chrome conversation tab IDs could not be saved: \(error.localizedDescription)" }
    }
}
