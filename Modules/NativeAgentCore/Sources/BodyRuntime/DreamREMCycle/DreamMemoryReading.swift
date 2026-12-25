import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DreamMemoryReading.swift` | Which memories a dream may read, by one decision for every read of the night (one that is over is not read), and the changed ones in the order they could first be read: whole entries that fit, how far that reached and how many wait for the next dream |

public struct DreamMemoryReading: Sendable {
    static let characters = 20_000
    static let entryLimit = 150
    public static let nothing = DreamMemoryReading(entries: [], reached: nil, waiting: 0)

    let entries: [String]
    let reached: Int64?
    let waiting: Int

    var text: String {
        entries.map { "- \($0)\n" }.joined()
            + (waiting == 0 ? "" : "(\(waiting) more changed after these and wait for my next dream.)\n")
    }

    static func eligible(_ records: [MindCore.MemoryRecord], dataRoot: URL) -> [MindCore.MemoryRecord] {
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, records.map(\.extras))
        return records.filter { record in
            (record.status ?? "active") == "active" && MemoryLifecycle.isRecallEligible(record.lifecycle) && !record.hasEnded()
                && !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !MemoryStorage.metadataFlag(record.extras, MemoryStorage.pendingAdmissionKey)
                && MemoryDataProvenance.sources(in: record.extras, trust: trust).isEmpty
        }
    }

    static func read(_ changed: [(seq: Int64, memory: MindCore.MemoryRecord)], dataRoot: URL) -> DreamMemoryReading {
        let allowed = Set(eligible(changed.map(\.memory), dataRoot: dataRoot).map(\.id))
        let owed = changed.filter { allowed.contains($0.memory.id) }
        var entries: [String] = [], used = 0
        for (_, record) in owed.prefix(entryLimit) {
            let changed = record.updatedAt.map { $0 == record.createdAt ? "" : " (last changed \($0))" } ?? ""
            let line = DreamPart.redact("\(record.createdAt)\(changed) — \(record.text.trimmingCharacters(in: .whitespacesAndNewlines))")
            guard entries.isEmpty || used + line.count <= characters else { break }
            entries.append(line)
            used += line.count
        }
        let waiting = owed.count - entries.count
        return DreamMemoryReading(entries: entries, reached: waiting > 0 ? owed[entries.count - 1].seq : changed.last?.seq, waiting: waiting)
    }
}
