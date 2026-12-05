import PersistenceCore
import Synchronization
// Blueprint: | `HistoryChatMessage.swift` | Retained row identity and immutable rendering memo |


public struct HistoryChatMessage: Sendable, Codable {
    public let role: String
    public let content: String
    public let timestamp: String
    public let extras: JSONValue?

    // Memoize only immutable row fields; Codable transports the original four fields without cached state.
    private let rendering = HistoryRenderingMemo()
    private enum CodingKeys: String, CodingKey { case role, content, timestamp, extras }

    package func renderedHistory(
        _ build: () -> SessionHistoryPromptRenderer.Renderable?
    ) -> SessionHistoryPromptRenderer.Renderable? {
        rendering.value(build)
    }

    public init(role: String, content: String, timestamp: String, extras: JSONValue?) {
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.extras = extras
    }
}

private final class HistoryRenderingMemo: Sendable {
    private enum State: Sendable {
        case unread
        case rendered(SessionHistoryPromptRenderer.Renderable?)
    }
    private let state = Mutex<State>(.unread)

    func value(_ build: () -> SessionHistoryPromptRenderer.Renderable?) -> SessionHistoryPromptRenderer.Renderable? {
        state.withLock { state in
            if case .rendered(let value) = state { return value }
            let value = build()
            state = .rendered(value)
            return value
        }
    }
}

extension HistoryChatMessage {
    package func historyIdentity() -> String? {
        if case .object(let record)? = extras,
           case .string(let id)? = record["id"], !id.isEmpty {
            return "id\u{1F}\(id)"
        }
        return nil
    }
}
