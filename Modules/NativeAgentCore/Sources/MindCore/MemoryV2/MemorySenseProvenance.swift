import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MemorySenseProvenance.swift` | `MemorySenseProvenance`: warnings and sense-version metadata |

public enum MemorySenseProvenance {
    public static let warning = "from a sense version later found wrong"
    public static func warning(in metadata: JSONValue?) -> String? {
        guard case .object(let object)? = metadata,
              object["sense_version_later_wrong"] == .bool(true) else { return nil }
        return warning
    }

    public static func presentation(_ text: String, metadata: JSONValue?) -> String {
        (warning(in: metadata).map { "[\($0)]\n" } ?? "") + text
    }

    static func stamping(_ metadata: JSONValue?, reads: SenseTurnReads?) throws -> JSONValue? {
        guard let reads = try reads?.snapshot(), !reads.isEmpty else { return metadata }
        var object: [String: JSONValue] = [:]
        if case .object(let value)? = metadata { object = value }
        var versions: [JSONValue] = []
        if case .array(let value)? = object["sense_versions"] { versions = value }
        for read in reads {
            let entry = JSONValue.object(["sense_id": .string(read.senseID), "version": .int(Int64(read.version))])
            if !versions.contains(entry) { versions.append(entry) }
        }
        object["sense_versions"] = .array(versions)
        return .object(object)
    }

    static func merging(existing: JSONValue?, incoming: JSONValue?) -> [String: JSONValue] {
        guard case .object(let new)? = incoming, case .array(let added)? = new["sense_versions"] else { return [:] }
        var versions: [JSONValue] = []
        if case .object(let old)? = existing, case .array(let saved)? = old["sense_versions"] { versions = saved }
        for entry in added where !versions.contains(entry) { versions.append(entry) }
        return ["sense_versions": .array(versions)]
    }

    static func addingVersions(from incoming: JSONValue?, to existing: JSONValue?) -> JSONValue? {
        let versions = merging(existing: existing, incoming: incoming)
        guard !versions.isEmpty else { return existing }
        return .object((existing?.objectValue ?? [:]).merging(versions) { _, new in new })
    }

    static func preserving(existing: JSONValue?, incoming: JSONValue?) throws -> JSONValue? {
        guard case .object(let old)? = existing,
              old["sense_versions"] != nil || old["sense_version_later_wrong"] == .bool(true) else { return incoming }
        guard case .object(var metadata)? = incoming else {
            throw MemoryStorageError.databaseUnavailable("memory metadata replacement must retain sense provenance")
        }
        for (key, value) in merging(existing: incoming, incoming: existing) { metadata[key] = value }
        if old["sense_version_later_wrong"] == .bool(true) { metadata["sense_version_later_wrong"] = .bool(true) }
        return .object(metadata)
    }
}
