import Foundation
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `HistoryPlace.swift` | `HistoryPlace`: where one saved message stands, its conversation and its row. The one owner of a held window's identity and of the `history:` pointer that opens it; a place saved with the message id alone still answers by that id |

package struct HistoryPlace: Sendable, Hashable {
    package let session: String?
    package let message: String

    init?(_ row: HistoryChatMessage) {
        guard let id = row.savedMessageID else { return nil }
        message = id
        session = row.session.flatMap { $0.isEmpty ? nil : $0 }
    }

    package init?(identity: String) {
        let parts = identity.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, parts[0] == "row" { session = parts[1]; message = parts[2] }
        else if parts.count == 2, parts[0] == "id" { session = nil; message = parts[1] }
        else { return nil }
    }

    init?(reference raw: String, session supplied: String?) {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let named: String?
        if raw.hasPrefix("history:") {
            let place = Self(locator: String(raw.dropFirst("history:".count)))
            guard !raw.hasSuffix("/"), !raw.hasPrefix("history:/") else { return nil }
            (named, message) = (place.session, place.message)
        } else if case .message(let id, let room)? = FaceLink(raw) {
            (named, message) = (room, id)
        } else {
            (named, message) = (nil, raw)
        }
        let room = supplied?.trimmedNonEmpty
        guard !message.isEmpty, named == nil || room == nil || room == named else { return nil }
        session = named ?? room
    }

    var reference: ExperienceStore.MessageTurn { .init(message, session: session) }

    private init(locator: String) {
        let parts = locator.split(separator: "/", maxSplits: 1).map(String.init)
        session = parts.count == 2 ? parts[0].trimmingCharacters(in: .whitespacesAndNewlines) : nil
        message = (parts.last ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var messageIdentity: String { "id\u{1F}\(message)" }

    package var identity: String {
        session.map { "row\u{1F}\($0)\u{1F}\(message)" } ?? messageIdentity
    }

    var locator: String { "history:" + (session.map { $0 + "/" } ?? "") + message }

    var pointer: String { "[context.expand \(locator)]" }

    func isHeld(in identities: Set<String>) -> Bool {
        identities.contains(identity) || identities.contains(messageIdentity)
    }

    func answers(_ saved: HistoryPlace) -> Bool {
        message == saved.message && (saved.session == nil || saved.session == session)
    }
}
