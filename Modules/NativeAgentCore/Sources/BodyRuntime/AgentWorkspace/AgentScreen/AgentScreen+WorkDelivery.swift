import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentScreen+WorkDelivery.swift` | Acknowledge exact work rows that reached model input |

extension AgentScreen {
    struct WorkRow: Sendable {
        let key: String
        let mark: Mark
        let text: String

        static func acknowledge(_ rows: [Self], root: URL, at: Date) {
            guard !rows.isEmpty else { return }
            let marks = Dictionary(rows.map { ($0.key, $0.mark) }, uniquingKeysWith: { a, b in a.at > b.at ? a : b })
            AgentScreen.markSeen(root, marks: marks, only: Set(marks.keys), looked: false, now: at)
        }
    }

    final class WorkDelivery: NativeAgentCore.TurnPart, Sendable {
        static let unset: WorkDelivery? = nil
        private static let heldKey = "work:held:"
        private let pending = Mutex<[WorkRow]>([])

        func offer(_ rows: [WorkRow]) {
            pending.withLock { $0.append(contentsOf: rows) }
        }

        func shown(in messages: [LLMMessage], calls: Set<String>) -> [WorkRow] {
            let rows = pending.withLock { $0 }
            guard !rows.isEmpty else { return [] }
            let text = messages.reversed().prefix { $0.role == .user }.flatMap(\.content).compactMap { block -> String? in
                switch block {
                case .toolResult(let id, let words, _) where calls.contains(id): return words
                default: return nil
                }
            }.joined(separator: "\n")
            return rows.filter { row in
                if text.contains(row.text) { return true }
                guard let encoded = try? JSONValue.string(row.text).serialize(pretty: false) else { return false }
                return text.contains(String(encoded.dropFirst().dropLast()))
            }
        }

        func commit(_ rows: [WorkRow], root: URL) {
            guard !rows.isEmpty else { return }
            pending.withLock { waiting in
                waiting.removeAll { row in rows.contains { $0.key == row.key && $0.mark == row.mark } }
            }
            WorkRow.acknowledge(rows, root: root, at: Date())
            HeldSends(dataRoot: root).considered(rows.compactMap { row in
                row.key.hasPrefix(Self.heldKey) && HeldSend.openMarks.contains(row.mark.fp) ? String(row.key.dropFirst(Self.heldKey.count)) : nil
            }, at: Date())
        }
    }
}
