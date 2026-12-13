import CryptoKit
import Foundation
import NativeAgentCore
import os
import NativeAgentShared
// Blueprint: | `SentConversation.swift` | `SentConversation`: the request a whole-request cache holds, sent back as the start of the next one |

struct SentConversation: Sendable, Codable {
    var wire: [Data]
    var hashes: [Data]
    var rowsAt: [Int: Int]
    var turnStart: Int
    var reply: String?

    static let ledger = Ledger()

    actor Ledger {
        private static let retentionLimit = 8

        private func folder(_ root: URL) -> URL { root.appendingPathComponent("providers/sent", isDirectory: true) }

        private func file(_ key: String, _ root: URL) -> URL {
            let name = key.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            return folder(root).appendingPathComponent(name + ".json")
        }

        func read(_ key: String, root: URL) throws -> SentConversation? {
            let path = file(key, root.standardizedFileURL)
            do {
                let data = try Data(contentsOf: path)
                let stored = try JSONDecoder().decode(Stored.self, from: data)
                guard stored.key == key else { throw CocoaError(.fileReadCorruptFile) }
                return stored.sent
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            } catch {
                throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                    detail: "Could not read the Gemini replay prefix: \(error.localizedDescription)")
            }
        }

        func write(_ key: String, _ value: SentConversation, root: URL) {
            let root = root.standardizedFileURL
            let directory = folder(root)
            do {
                let data = try JSONEncoder().encode(Stored(key: key, sent: value))
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: file(key, root), options: [.atomic])
            } catch {
                nativeLog("Could not save the Gemini replay prefix: %@", error.localizedDescription, level: .error)
                return
            }
            do {
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
                let dated = try files.filter { $0.pathExtension == "json" }.map { url in
                    guard let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                        throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
                    }
                    return (url: url, date: date)
                }.sorted { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }
                for entry in dated.dropLast(Self.retentionLimit) {
                    try FileManager.default.removeItem(at: entry.url)
                }
            } catch {
                nativeLog("Could not trim the Gemini replay cache: %@", error.localizedDescription, level: .error)
            }
        }

        private struct Stored: Codable {
            var key: String
            var sent: SentConversation
        }
    }

    static func plan(after prior: SentConversation?, rendered: [[Data]], agreed: [[Data]], messages: [LLMMessage], limit: Int) -> (next: SentConversation, grown: Int) {
        var chain = SHA256()
        chain.update(data: Data("sent-conversation:exact-history".utf8))
        var hashes = [Data(chain.finalize())]
        var rowsAt = [0: 0]
        var plain: [Data] = []
        for (index, rows) in rendered.enumerated() {
            for row in agreed[index] {
                chain.update(data: Data("\(row.count):".utf8))
                chain.update(data: row)
            }
            chain.update(data: Data("|".utf8))
            hashes.append(Data(chain.finalize()))
            plain += rows
            rowsAt[index + 1] = plain.count
        }
        let count = rendered.count
        let fresh = SentConversation(wire: plain, hashes: hashes, rowsAt: rowsAt, turnStart: max(0, count - 1), reply: nil)
        guard let prior, count > 0, messages.count == count, agreed.count == count else { return (fresh, 0) }
        let start = prior.turnStart
        var next: SentConversation?
        if let reply = prior.reply, count >= 3, start == count - 3,
           prior.hashes.indices.contains(count - 2), hashes[count - 2] == prior.hashes[count - 2],
           prior.rowsAt[count - 2] == prior.wire.count,
           messages[start].role == .user, messages[start + 1].role == .assistant, messages[count - 1].role == .user,
           let replyRows = try? chatCompletionsMessages(from: .assistantText(reply)).map({
               try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])
           }), agreed[start + 1] == replyRows {
            let wire = prior.wire + replyRows + rendered[count - 1]
            var anchors = prior.rowsAt.filter { $0.key <= start }
            anchors[count - 1] = prior.wire.count + replyRows.count
            anchors[count] = wire.count
            next = SentConversation(wire: wire, hashes: hashes, rowsAt: anchors, turnStart: count - 1, reply: nil)
        } else if let at = prior.rowsAt.keys.filter({ $0 <= count && prior.hashes.indices.contains($0) && hashes[$0] == prior.hashes[$0] }).max(),
                  let kept = prior.rowsAt[at] {
            var wire = Array(prior.wire.prefix(kept))
            var anchors = prior.rowsAt.filter { $0.key <= at }
            for index in at..<count {
                wire += rendered[index]
                anchors[index + 1] = wire.count
            }
            next = SentConversation(wire: wire, hashes: hashes, rowsAt: anchors, turnStart: at > start ? start : count - 1, reply: nil)
        }
        let plainBytes = plain.reduce(0) { $0 + $1.count }
        guard let next else { return (fresh, 0) }
        let bytes = next.wire.reduce(0) { $0 + $1.count }
        guard bytes > plainBytes else { return (next, 0) }
        guard bytes <= 2 * plainBytes, bytes <= limit else { return (fresh, 0) }
        return (next, bytes - plainBytes)
    }
}
