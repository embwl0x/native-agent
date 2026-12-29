import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `BannerReplies.swift` | `BannerReplies`: the one owner of what the user typed into a notification, kept in this app's own preferences before anything else happens and handed to the window one at a time until each one lands; only an unaddressed notice starts a conversation, and only once the window stands; a named answer goes by its conversation and message, and a missing conversation leaves the words unsent; handed again each time the window connects, never twice for a message its conversation already holds; one the conversation refused is kept with the reason and stands there unsent, also in a window opened later, until it goes or the user lets it go; a notification about one says why it waits, never the words |

extension NativeAgentNotificationActions.Response {
    func typed(as id: UUID = UUID()) -> BannerReply? {
        guard category == NativeAgentNotificationActions.messageCategory, action == NativeAgentNotificationActions.reply,
              let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let message = route[NativeAgentNotificationRoute.messageKey] ?? route["messageId"]
        let session = sessionID ?? route["sessionId"]
        let alert: InHand
        if let message, !message.allSatisfy(\.isWhitespace) {
            alert = InHand(.alert, line: "The answer I sent you", message: message, session: session)
        } else {
            let words = [title, body].filter { !$0.allSatisfy(\.isWhitespace) }
            alert = InHand(.alert, line: words.first ?? "A notification", message: "", words: words.joined(separator: "\n"), session: session)
        }
        let place = session ?? (newConversation && message == nil ? id.uuidString : "")
        return BannerReply(id: id, session: place, text: text, alert: alert)
    }
}

@MainActor
final class BannerReplies {
    static let shared = BannerReplies()
    private static let key = "notificationReplies"
    private var handing: Task<[UUID: any Error], Error>?

    @discardableResult
    func take(_ reply: BannerReply, from action: NativeAgentNotificationActions.Response) throws -> Task<Void, Never> {
        try store(reply, at: reply.id)
        return Task { await go(reply, from: action) }
    }

    private func go(_ reply: BannerReply, from action: NativeAgentNotificationActions.Response) async {
        await NativeAgentNotificationActions.noteOpened(action)
        do {
            try await ApplicationLifetime.shared.prepare(quietly: true)
            if let failure = try await hand()[reply.id] { throw failure }
        } catch {
            let reason = error is CancellationError ? "" : error.localizedDescription + " "
            NativeAgentNotifications.post(title: "Your reply is waiting", body: reason + "I kept it, and it goes as soon as our chat is up.",
                                          userInfo: [NativeAgentNotificationActions.sessionKey: reply.session])
        }
    }

    @discardableResult
    func hand() async throws -> [UUID: any Error] {
        let earlier = handing
        let now = Task {
            _ = await earlier?.result
            var failures: [UUID: any Error] = [:]
            for reply in try kept() {
                do { try await land(reply) } catch { failures[reply.id] = error }
            }
            return failures
        }
        handing = now
        return try await now.value
    }

    private func land(_ kept: BannerReply) async throws {
        guard let engine = ApplicationLifetime.shared.appModel?.engine else { throw CancellationError() }
        var reply = kept
        guard NativeAgentChatSessionID.normalizedPathComponent(reply.session) == reply.session else {
            return try refuse(reply, because: "I couldn’t identify the conversation this came from.")
        }
        let place = try await engine.transcripts.readSessionIdentity(reply.session)
        if place != nil, try await engine.transcripts.savedMessage(reply.id.uuidString, in: reply.session) != nil {
            return try letGo(reply.id)
        }
        let startsChat = reply.alert.session == nil && reply.alert.message.isEmpty && reply.session == reply.id.uuidString
        guard place?.archived != true, place != nil || startsChat else {
            return try refuse(reply, because: "The conversation this came from is archived or gone.")
        }
        try await AppDelegate.windowStands()
        if place == nil {
            _ = try await engine.transcripts.sessionTransactions.create(store: engine.transcripts, id: reply.session)
            engine.transcripts.setMessages([], for: reply.session)
        }
        if let refusal = try await AppDelegate.carry(reply) {
            reply.refused = refusal.message
            try store(reply, at: reply.id)
            NativeAgentNotifications.post(title: "Your reply didn't go",
                body: refusal.message + " It's in the conversation, where you can send it again.",
                userInfo: [NativeAgentNotificationActions.sessionKey: reply.session])
        } else if reply.refused == nil { try letGo(reply.id) }
    }

    private func refuse(_ kept: BannerReply, because reason: String) throws {
        guard kept.refused != reason else { return }
        var reply = kept
        reply.refused = reason
        try store(reply, at: reply.id)
        NativeAgentNotifications.post(title: "Your reply didn’t go", body: reason + " I kept your reply unsent on this Mac.")
    }

    func letGo(_ id: UUID) throws { try store(nil, at: id) }

    private func store(_ reply: BannerReply?, at id: UUID) throws {
        let key = id.uuidString, defaults = UserDefaults.standard
        var rows = try saved()
        var next = reply
        if let reply, let prior = rows[key] {
            let held = try decode(prior, at: key)
            guard held.session == reply.session, held.text == reply.text, held.alert == reply.alert else { throw CocoaError(.fileReadCorruptFile) }
            if reply.refused == nil { next = held }
        } else if reply?.refused != nil { return }
        let data = try next.map { try JSONEncoder().encode($0) }
        rows[key] = data
        defaults.set(rows, forKey: Self.key)
        guard defaults.synchronize(), let written = defaults.dictionary(forKey: Self.key),
              data == nil ? written[key] == nil : written[key] as? Data == data else { throw CocoaError(.fileWriteUnknown) }
    }

    private func saved() throws -> [String: Any] {
        guard let raw = UserDefaults.standard.object(forKey: Self.key) else { return [:] }
        guard let rows = raw as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        return rows
    }

    private func decode(_ row: Any, at key: String) throws -> BannerReply {
        guard let data = row as? Data else { throw CocoaError(.fileReadCorruptFile) }
        let reply = try JSONDecoder().decode(BannerReply.self, from: data)
        guard key == reply.id.uuidString else { throw CocoaError(.fileReadCorruptFile) }
        return reply
    }

    private func kept() throws -> [BannerReply] {
        try saved().compactMap { id, row -> BannerReply? in
            do { return try decode(row, at: id) } catch {
                ModuleLog.app("[notification] a kept reply could not be read: %@ %@", id, error.localizedDescription)
                return nil
            }
        }.sorted { $0.at < $1.at }
    }
}
