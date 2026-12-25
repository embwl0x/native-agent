import Foundation
import PersistenceCore
// Blueprint: | `TelegramUpdateInbox+Belonging.swift` | What a new Telegram message has to do with those already claimed: a part or a correction goes into a claim whose turn has not begun, and names what it belongs to when it has; `begin` starts a turn only on the message as it stands; what the agent sent, found again by its message number |

extension TelegramUpdateInbox {
    enum Belonging: Sendable {
        case arrival(TelegramUpdate), held, unheldEdit
    }

    func belonging(_ update: TelegramUpdate) async throws -> Belonging {
        guard let message = update.message, update.isEdit == true || message.mayBelong else { return .arrival(update) }
        return try await DurableFiles.withFileLock(indexPath) {
            guard !FileManager.default.fileExists(atPath: claimPath(updateId: update.updateId).path) else { return .arrival(update) }
            var arriving = update
            var index = try await loadIndex()
            let earlier = index.entries.values
                .filter { $0.damaged != true && $0.updateId >= 0 && $0.updateId < update.updateId && $0.chat == message.chatId }
                .sorted { $0.updateId > $1.updateId }
            for entry in earlier {
                guard var claim = try await readable(entry, in: &index) else { continue }
                guard let said = claim.update.message, said.destination == message.destination else { continue }
                if update.isEdit == true {
                    guard let before = said.all.first(where: { $0.messageId == message.messageId }) else { continue }
                    guard !before.isSame(as: message) else { return .held }
                    guard claim.isOpen, !before.isCommand else {
                        arriving.message?.before = before.said ?? "(no words)"
                        arriving.message?.isLate = claim.assistantRunId == nil ? nil : true
                        return .arrival(arriving)
                    }
                    claim.update.message = said.corrected(by: message)
                } else {
                    guard said.fromUserId == message.fromUserId else { continue }
                    guard !said.all.contains(where: { $0.messageId == message.messageId }) else { return .held }
                    guard let whole = claim.update.taking(update) else { return .arrival(update) }
                    guard claim.isOpen else {
                        arriving.message?.isLate = claim.assistantRunId == nil ? nil : true
                        return .arrival(arriving)
                    }
                    claim.update = whole
                }
                try await rewrite(claim, in: index)
                return .held
            }
            return update.isEdit == true ? .unheldEdit : .arrival(update)
        }
    }

    func begin(_ seen: TelegramUpdate) async throws -> TelegramUpdate {
        try await DurableFiles.withFileLock(indexPath) {
            var claim = try self.claim(updateId: seen.updateId)
            guard claim.update == seen, claim.begun != true else { return claim.update }
            claim.begun = true
            try await rewrite(claim, in: loadIndex())
            return seen
        }
    }

    func sent(_ ids: Set<Int>, chat: Int) async throws -> [Int: TelegramSaying.Sent] {
        try await DurableFiles.withFileLock(indexPath) {
            var found: [Int: TelegramSaying.Sent] = [:]
            var index = try await loadIndex()
            for entry in index.entries.values where entry.damaged != true && entry.chat == chat {
                guard let claim = try await readable(entry, in: &index), claim.update.message?.chatId == chat,
                      let delivery = claim.assistantDelivery else { continue }
                for (position, id) in (delivery.fileMessageIds ?? []).enumerated() {
                    guard let id, ids.contains(id) else { continue }
                    if delivery.ending(position) == .smaller {
                        if let copy = delivery.smallerCopies?[id] {
                            found[id] = .init(file: URL(fileURLWithPath: copy.path), digest: copy.digest)
                        }
                    } else if let path = delivery.imagePaths?.dropFirst(position).first {
                        found[id] = .init(file: URL(fileURLWithPath: path))
                    }
                }
                for id in delivery.confirmedMessageIds where ids.contains(id) { found[id] = .init(words: delivery.reply) }
                if found.count == ids.count { break }
            }
            return found
        }
    }

    private func readable(_ entry: InboxClaimIndex.Entry, in index: inout InboxClaimIndex) async throws -> TelegramUpdateClaim? {
        let claim = try readClaim(entry, settingAsideIn: &index)
        if index.entries[entry.updateId] != entry { try await writeIndex(index) }
        return claim
    }
}

private extension TelegramMessage {
    var mayBelong: Bool { fields["media_group_id"] != nil || isForwarded }
}
