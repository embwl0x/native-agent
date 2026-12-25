import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `KnownAlerts.swift` | Takes back the delivered alerts whose matter the user now knows, by the alert itself, for the app when it runs and for its notification extension when the next alert comes |

enum KnownAlerts {
    static func withdraw(_ words: [KnownWord]) async {
        let events = Set(words.compactMap(\.event))
        guard !events.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let known = await center.deliveredNotifications().filter { alert in
            NativeAgentRemoteNotificationPayload.matches(alert.request, events: events)
        }.map(\.request.identifier)
        if !known.isEmpty { center.removeDeliveredNotifications(withIdentifiers: known) }
    }

    static func withdraw(in store: ZoneStore) async throws {
        await withdraw(try store.letters(pen: .agent).compactMap { try? $0.read(ZoneLetter.self) }
            .flatMap { KnownWord.words(in: $0.message) ?? [] })
    }
}
