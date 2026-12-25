import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TelegramMessage+Belonging.swift` | Which Telegram messages are one act of their sender: the pictures of one album, and what was forwarded together with the words sent along; what an edit changed, and what stands in the message after it |

extension TelegramMessage {
    var fields: [String: JSONValue] { extras?.objectValue ?? [:] }
    var said: String? { text.trimmedNonEmpty ?? fields["caption"]?.trimmedString }
    var isForwarded: Bool { fields["forward_origin"] != nil }
    var isOwn: Bool { !isForwarded && fields["via_bot"] == nil }
    var isCommand: Bool { isOwn && said?.hasPrefix("/") == true }
    var all: [TelegramMessage] { [self] + (parts ?? []) }
    var album: String? { fields["media_group_id"]?.stringValue }

    func takes(_ next: TelegramMessage) -> Bool {
        guard next.destination == destination, next.fromUserId == fromUserId, before == nil else { return false }
        let last = parts?.last ?? self
        if let album = last.album, album == next.album { return true }
        guard next.isForwarded, !last.isCommand, next.date <= last.date || next.date - 1 == last.date else { return false }
        return last.isForwarded || last.text.trimmedNonEmpty != nil
    }

    func taking(_ next: TelegramMessage) -> TelegramMessage {
        var whole = self
        whole.parts = (parts ?? []) + next.all.map { part in
            var part = part
            part.parts = nil
            return part
        }
        return whole
    }

    func corrected(by edit: TelegramMessage) -> TelegramMessage {
        var whole = self
        if messageId == edit.messageId {
            whole = edit
            whole.parts = parts
        } else {
            whole.parts = parts?.map { $0.messageId == edit.messageId ? edit : $0 }
        }
        whole.isLate = isLate
        whole.before = before
        return whole
    }

    func isSame(as edit: TelegramMessage) -> Bool {
        said == edit.said && TelegramContent(fields, anyKind: true).things.map(\.unique) == TelegramContent(edit.fields, anyKind: true).things.map(\.unique)
    }
}

extension TelegramUpdate {
    func taking(_ next: TelegramUpdate) -> TelegramUpdate? {
        guard isEdit != true, next.isEdit != true, callbackQuery == nil, let mine = message, let other = next.message, mine.takes(other) else { return nil }
        var whole = self
        whole.message = mine.taking(other)
        whole.through = max(through ?? updateId, next.through ?? next.updateId)
        return whole
    }

    static func together(_ updates: [TelegramUpdate]) -> [TelegramUpdate] {
        updates.reduce(into: []) { sayings, next in
            if let whole = sayings.last?.taking(next) { sayings[sayings.count - 1] = whole } else { sayings.append(next) }
        }
    }
}
