import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ContactReadings.swift` | Gives each contact's summary and thread one rising revision: the same sources keep theirs, a later reading of changed sources takes a higher one, and a reading overtaken by another is read again |

struct ContactReadingSource: Equatable, Sendable {
    var name: String
    var owners: [String]
    var doors: [String: String]
    var dotAvailable: Bool?
    var transcripts: [String: SnapshotTailOpLog.FileStamp?]
    var fetched: [String: Set<String>]?
    var records: [AgentConversationRecord]
    var issue: String?
    var working: Set<String>
    var heldAnswers: Set<String>
    var jobs: [AgentContactThreadLine] = []
    var row: MobileAgentRow? = nil
}

enum ContactReadings {
    private struct Held {
        var last: Int64 = 0
        var readings: [String: (revision: Int64, source: ContactReadingSource)] = [:]
    }

    private static let held = Mutex<[String: Held]>([:])

    static func begin(_ root: URL) -> Int64 {
        held.withLock { roots in
            var kept = roots[key(root)] ?? Held()
            kept.last = max(kept.last + 1, Int64(Date().timeIntervalSince1970 * 1_000))
            roots[key(root)] = kept
            return kept.last
        }
    }

    static func settle(_ contact: String, _ source: ContactReadingSource, begun: Int64, root: URL) -> Int64? {
        held.withLock { roots in
            var kept = roots[key(root)] ?? Held()
            if let reading = kept.readings[contact] {
                if reading.source == source { return reading.revision }
                if reading.revision > begun { return nil }
            }
            kept.readings[contact] = (begun, source)
            roots[key(root)] = kept
            return begun
        }
    }

    private static func key(_ root: URL) -> String { root.standardizedFileURL.path }
}
