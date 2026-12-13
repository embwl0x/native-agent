import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `BotEventIntake.swift` | `BotEventIntake` enum; `router`, `slackMessage` |

public enum BotEventIntake {
    static func router(dataRoot: URL, unattendedRefusal: @escaping @Sendable () async -> JSONValue?) -> BotEventRouter {
        BotEventRouter(dataRoot: dataRoot, unattendedRefusal: unattendedRefusal)
    }

    public static func slackMessage(
        channelId: String,
        text: String,
        userId: String,
        eventId: String,
        dataRoot: URL,
        unattendedRefusal: @escaping @Sendable () async -> JSONValue?
    ) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let event = BotIncomingEvent(id: eventId, source: .slack, target: channelId, text: trimmed, verifiedUserID: userId)
        _ = try await router(dataRoot: dataRoot, unattendedRefusal: unattendedRefusal).deliver(event, scope: BotRunScope())
    }
}
