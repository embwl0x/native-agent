import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `HistoryChatMessage.swift` | Retain the checked row's date and contact classification, and compute its replay shape and rendering on demand |


public struct HistoryChatMessage: Sendable, Codable {
    public let role: String
    public let content: String
    public let timestamp: String
    public let extras: JSONValue?

    private let rendering: HistoryRenderingMemo
    private enum CodingKeys: String, CodingKey { case role, content, timestamp, extras }

    var recordedDate: Date? { rendering.date }
    var needsContactName: Bool { rendering.needsContactName }
    var replayShape: SessionHistoryPromptRenderer.Shape {
        rendering.shape.withLock { shape in
            if let shape { return shape }
            let measured = SessionHistoryPromptRenderer.Shape(self)
            shape = measured
            return measured
        }
    }

    package func renderedHistory(
        _ build: () -> SessionHistoryPromptRenderer.Renderable?
    ) -> SessionHistoryPromptRenderer.Renderable? {
        rendering.value(build)
    }

    public init(role: String, content: String, timestamp: String, extras: JSONValue?) {
        self.init(role: role, content: content, timestamp: timestamp, extras: extras,
                  date: NativeTimestampFormat.parseISO8601FractionalFirst(timestamp),
                  needsContactName: role == "user" && extras?.objectValue.map { ContactThread.Line($0).source != nil } == true)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(role: values.decode(String.self, forKey: .role), content: values.decode(String.self, forKey: .content),
                      timestamp: values.decode(String.self, forKey: .timestamp), extras: values.decodeIfPresent(JSONValue.self, forKey: .extras))
    }

    init(role: String, content: String, timestamp: String, extras: JSONValue?, date: Date?, needsContactName: Bool) {
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.extras = extras
        rendering = HistoryRenderingMemo(date: date, needsContactName: needsContactName)
    }
}

private final class HistoryRenderingMemo: Sendable {
    let date: Date?
    let needsContactName: Bool
    let shape = Mutex<SessionHistoryPromptRenderer.Shape?>(nil)

    init(date: Date?, needsContactName: Bool) {
        self.date = date
        self.needsContactName = needsContactName
    }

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
    var awaitingConsumption: Bool {
        extras?.objectValue?["metadata"]?.objectValue?["awaitingConsumption"] == .bool(true)
    }

    var savedMessageID: String? {
        if case .object(let record)? = extras,
           case .string(let id)? = record["id"], !id.isEmpty {
            return id
        }
        return nil
    }

    package func historyIdentity() -> String? {
        savedMessageID.map { "id\u{1F}\($0)" }
    }
}
