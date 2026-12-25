import CryptoKit
import Foundation
import NativeAgentShared
// Blueprint: | `CallLedger.swift` | `CallLedger`: the metadata a receipt's nested call keeps, its result's measured identity and bounded shape (types, counts and identifier-shaped key names, never content), and its artifacts |

public enum CallLedger {
    public static let kept: Set<String> = [
        "n", "line", "step", "run", "call", "ids", "version", "card_id", "reason_given",
        "status", "reason", "detail", "expected", "execution", "effects", "changed", "side_effects",
        "try_instead", "remedy", "argument_path", "argument_form", "understood", "next_call", "undo",
        "read_only", "irreversible", "did", "came", "captured", "would_card", "approver", "would_hand_back",
        "result_bytes", "result_digest", "artifacts", "exact_read", "message_facts",
    ]

    public static func replayed(_ row: JSONValue) -> JSONValue {
        guard case .object(var fields) = row else { return row }
        fields["exact_read"] = nil
        return .object(fields)
    }

    public static func published(_ row: JSONValue) -> JSONValue {
        guard case .object(let fields) = row else { return .null }
        var kept = fields.filter { Self.kept.contains($0.key) || $0.key == "result" }
        if kept["artifacts"] == nil, let made = storedArtifacts(fields) { kept["artifacts"] = made }
        return .object(withoutResult(kept))
    }

    static func storedArtifacts(_ fields: [String: JSONValue]) -> JSONValue? {
        let at = fields["at"]?.objectValue.map(places) ?? [:]
        let outer = fields["read_only"] == .bool(false) ? fields["result"]?.objectValue.map(places) ?? [:] : [:]
        var made: [String: JSONValue] = [:]
        if !at.isEmpty || !outer.isEmpty { made["at"] = .object(at.isEmpty ? outer : at) }
        made["images"] = images(fields["images"])
        return made.isEmpty ? nil : .object(made)
    }

    public static func withoutResult(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        var fields = fields
        guard let result = fields.removeValue(forKey: "result") else { return fields }
        let identity = (try? measured(result)) ?? ["result_bytes": .null]
        return fields.merging(identity) { own, _ in own }
    }

    public static func measured(_ result: JSONValue) throws -> [String: JSONValue] {
        let bytes = try result.serializedData(pretty: false)
        let digest = SHA256Hex.encode(SHA256.hash(data: bytes).prefix(8))
        return ["result_bytes": .int(Int64(bytes.count)), "result_digest": .string(digest)]
    }

    public static func shape(_ value: JSONValue, compact: Bool = false) -> JSONValue {
        func named(_ key: String) -> Bool {
            (1...32).contains(key.utf8.count) && key.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }
        }
        func summary(_ value: JSONValue) -> String {
            switch value {
            case .null: "null"
            case .bool: "boolean"
            case .int, .double: "number"
            case .string(let text): "string of \(text.count) characters"
            case .array(let items): "list of \(items.count)"
            case .object(let fields):
                "object with \(fields.count) keys" + (fields.keys.contains(where: named)
                    ? ": " + fields.keys.filter(named).sorted().prefix(8).joined(separator: ", ") : "")
            }
        }
        if compact { return .string(summary(value)) }
        let shape: JSONValue
        switch value {
        case .array(let items):
            shape = .object(["list_of": .int(Int64(items.count)), "first": items.first.map { .string(summary($0)) } ?? .null])
        case .object(let fields):
            let keys = fields.keys.filter(named).sorted().prefix(24)
            shape = .object(["keys": .object(Dictionary(uniqueKeysWithValues: keys.map { ($0, JSONValue.string(summary(fields[$0] ?? .null))) })),
                             "other_keys": .int(Int64(fields.count - keys.count))])
        default:
            shape = .string(summary(value))
        }
        return ((try? shape.serialize(pretty: false).utf8.count) ?? .max) <= 2_048 ? shape : .string(summary(value))
    }

    public static func artifacts(of receipt: JSONValue) -> JSONValue? {
        guard case .object(let fields) = receipt else { return nil }
        let body = fields["action"] == nil ? fields : fields["result"]?.objectValue ?? [:]
        var made: [String: JSONValue] = [:]
        if fields["read_only"] != .bool(true) {
            let at = places(body).isEmpty ? places(fields) : places(body)
            if !at.isEmpty { made["at"] = .object(at) }
        }
        made["images"] = images(body["images"])
        return made.isEmpty ? nil : .object(made)
    }

    public static func texts(_ output: JSONValue) -> [String] {
        switch output {
        case .string(let text): return [text]
        case .array(let items): return items.flatMap(texts)
        case .object(let fields): return Array(fields.keys) + fields.values.flatMap(texts)
        default: return []
        }
    }

    public static func shown(_ row: JSONValue, naming said: [String]) -> JSONValue {
        guard case .object(var fields) = row, case .object(var made)? = fields["artifacts"], case .array(let images)? = made["images"] else { return row }
        let named = images.filter { image in
            guard case .string(let path)? = image.objectValue?["path"], !path.isEmpty else { return false }
            return said.contains { $0.contains(path) }
        }
        made["images"] = named.isEmpty ? nil : .array(named)
        fields["artifacts"] = made.isEmpty ? nil : .object(made)
        return .object(fields)
    }

    public static func places(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        fields.filter { key, value in
            guard ["path", "destination", "cwd"].contains(key), case .string(let place) = value else { return false }
            return place.hasPrefix("/")
        }
    }

    public static func images(_ value: JSONValue?) -> JSONValue? {
        guard case .array(let images)? = value else { return nil }
        let made = images.compactMap { image -> JSONValue? in
            guard case .object(let made) = image, let path = made["path"] else { return nil }
            return .object(["path": path])
        }
        return made.isEmpty ? nil : .array(made)
    }
}
