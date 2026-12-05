import CryptoKit
import Foundation
import NativeAgentCore
// Blueprint: | `SentConversation.swift` | `SentConversation`: the request a whole-request cache holds, sent back as the start of the next one |

struct SentConversation: Sendable, Codable {
    var wire: [Data]
    var hashes: [Data]
    var rowsAt: [Int: Int]
    var turnStart: Int
    var reply: String?

    static let ledger = Ledger()

    actor Ledger {
        private var kept: [String: SentConversation] = [:]
        private var order: [String] = []
        private var listed: Set<String> = []

        private func folder(_ root: URL) -> URL { root.appendingPathComponent("providers/sent", isDirectory: true) }

        private func file(_ key: String, _ root: URL) -> URL {
            let name = key.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            return folder(root).appendingPathComponent(name + ".json")
        }

        private func list(_ root: URL) {
            guard listed.insert(root.path).inserted else { return }
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder(root), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let dated = files.filter { $0.pathExtension == "json" }.map { url in
                (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }.sorted { $0.1 < $1.1 }
            for (url, _) in dated.dropLast(8) { try? FileManager.default.removeItem(at: url) }
            for (url, _) in dated.suffix(8) {
                guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(Stored.self, from: data) else {
                    try? FileManager.default.removeItem(at: url)
                    continue
                }
                order.append(value.key)
                kept[value.key] = value.sent
            }
        }

        func read(_ key: String, root: URL) -> SentConversation? {
            list(root)
            return kept[key]
        }

        func write(_ key: String, _ value: SentConversation, root: URL) {
            list(root)
            order.removeAll { $0 == key }
            order.append(key)
            kept[key] = value
            while order.count > 8 {
                let gone = order.removeFirst()
                kept.removeValue(forKey: gone)
                try? FileManager.default.removeItem(at: file(gone, root))
            }
            guard let data = try? JSONEncoder().encode(Stored(key: key, sent: value)) else { return }
            try? FileManager.default.createDirectory(at: folder(root), withIntermediateDirectories: true)
            try? data.write(to: file(key, root), options: [.atomic])
        }

        private struct Stored: Codable {
            var key: String
            var sent: SentConversation
        }
    }

    /// `rendered` holds each message's rows as this request would send them fresh, `agreed` the same rows before any provider signature was added. The plan keeps what was already sent wherever the conversation
    /// still agrees with it: a turn that follows a finished one starts with that turn's last request and its reply, exactly as sent. `limit` is the
    /// model's window; what is kept never passes twice the fresh request or a third of the window.
    static func plan(after prior: SentConversation?, rendered: [[Data]], agreed: [[Data]], messages: [LLMMessage], limit: Int) -> (next: SentConversation, grown: Int) {
        var chain = SHA256()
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
        if let reply = prior.reply, count == start + 3, start < prior.hashes.count, hashes[start] == prior.hashes[start],
           messages[start].role == .user, messages[start + 1].role == .assistant, messages[count - 1].role == .user,
           text(messages[start + 1]).contains(reply.prefix(120)),
           let row = try? JSONSerialization.data(withJSONObject: ["role": "assistant", "content": reply], options: [.sortedKeys]) {
            let wire = prior.wire + [row] + rendered[count - 1]
            var anchors = prior.rowsAt.filter { $0.key <= start }
            anchors[count - 1] = prior.wire.count + 1
            anchors[count] = wire.count
            next = SentConversation(wire: wire, hashes: hashes, rowsAt: anchors, turnStart: count - 1, reply: nil)
        } else if let at = prior.rowsAt.keys.filter({ $0 <= count && $0 < prior.hashes.count && hashes[$0] == prior.hashes[$0] }).max(),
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

    private static func text(_ message: LLMMessage) -> String {
        message.content.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }
}
