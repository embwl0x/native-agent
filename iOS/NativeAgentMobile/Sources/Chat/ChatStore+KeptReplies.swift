import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+KeptReplies.swift` | A reply typed into a notification, kept in this app's own preferences from the moment it is typed until the saved chat holds it, then given its turn in the conversation’s send queue inside the notification callback |

extension ChatStore {
    private static let repliesKey = "notificationReplies"

    private var keptReplies: [String: Data] {
        get { UserDefaults.standard.dictionary(forKey: Self.repliesKey) as? [String: Data] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.repliesKey) }
    }

    func keepReply(_ reply: OutgoingSend) async throws {
        keptReplies[reply.id.uuidString] = try JSONEncoder().encode(reply)
        await restored()
        if isOnlyKept(reply.id) {
            do { try await takeKeptReplies() }
            catch {
                guard !isOnlyKept(reply.id) else { throw error }
                errorBanner = "I couldn’t read another saved reply on this \(PhoneDevice.name)."
            }
        }
        guard let row = outgoingSend(reply.id), canDeliverQueuedSend(row), row.stopped == nil else { return }
        advance()
        for earlier in outgoing.prefix(while: { $0.id != reply.id }) where earlier.sessionID == reply.sessionID {
            guard inFlightSends[reply.id] == nil, outgoingSend(reply.id)?.reached == .waiting else { break }
            await inFlightSends[earlier.id]?.value
        }
        await inFlightSends[reply.id]?.value
    }

    func isOnlyKept(_ id: UUID) -> Bool { keptReplies[id.uuidString] != nil }

    func takeKeptReplies() async throws {
        let kept = keptReplies
        guard !kept.isEmpty else { return }
        guard admitChatMutation() else { throw DeviceSyncError.underlying(message: chatMutationRefusal ?? "Your saved messages are still loading.") }
        var taken: [OutgoingSend] = [], unread: (any Error)?
        for row in kept.values {
            do { taken.append(try JSONDecoder().decode(OutgoingSend.self, from: row)) }
            catch { unread = error }
        }
        for reply in taken.sorted(by: { $0.createdAt < $1.createdAt }) where !wasSubmitted(reply.id) {
            outgoing.append(reply)
        }
        try await checkpoint()
        for reply in taken { keptReplies[reply.id.uuidString] = nil }
        if let unread { throw unread }
    }
}
