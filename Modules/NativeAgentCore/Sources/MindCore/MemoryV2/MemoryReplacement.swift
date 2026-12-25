import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryReplacement.swift` | What a memory is now: `StoredMemory.isHeld`, the one answer to whether the agent goes by it; the two metadata keys that name what replaced it, read in one place; and where that chain ends (held, past, or really gone) |

public enum MemoryReplacement: Sendable {
    case held(StoredMemory), past, gone

    static let keys = ["corrected_by", "superseded_by"]
    static let sql = "COALESCE(" + keys.map { "json_extract(metadata_json, '$.\($0)')" }.joined(separator: ", ") + ")"

    static func id(in metadata: JSONValue?) -> String? {
        keys.lazy.compactMap { metadata?.objectValue?[$0]?.stringValue }.first
    }
}

extension StoredMemory {
    public func isHeld(at now: Date = Date()) -> Bool {
        status == "active" && MemoryLifecycle.isRecallEligible(lifecycle) && MemoryRecallScoring.hasStarted(validFrom: validFrom, at: now)
    }

    public var isReplaced: Bool { MemoryReplacement.id(in: metadata) != nil }
}
