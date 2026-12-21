import Foundation
import CryptoKit
import PersistenceCore
import NativeAgentShared

// Blueprint: | `RequestPrefixReceipt.swift` | `RequestPrefixReceipt`: hash exact bytes without retaining prompt text: each input item, a running ladder over every 16 KB of the body, the order of its members and its settings, and on Responses routes alone the authored stable segment apart from the whole transmitted instructions, so two calls show the byte where they part |

enum RequestPrefixReceipt {
    static func payload(_ data: Data, prefix: ConversationPrefixTelemetrySnapshot) throws -> [String: JSONValue] {
        let bytes = Array(data)
        func slice(_ range: Range<Int>) -> Data {
            data[(data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound)]
        }
        func members(_ range: Range<Int>) throws -> [String: Range<Int>] {
            guard bytes.indices.contains(range.lowerBound), bytes[range.lowerBound] == 123 else { return [:] }
            return try JSONByteScanner.members(bytes, from: range.lowerBound).members.reduce(into: [:]) {
                $0[$1.key] = $1.valueStart..<$1.end
            }
        }
        let root = try members(0..<bytes.count)
        let tools = root["tools"].map(slice) ?? Data()
        var stable: [Range<Int>] = []
        var chatItems: [Range<Int>]?
        let instructions = root["system"] == nil ? root["instructions"] : nil
        if let system = root["system"] {
            let blocks = try JSONByteScanner.elements(bytes, from: system.lowerBound)
            if let end = try blocks.lastIndex(where: { try members($0)["cache_control"] != nil }) {
                stable = Array(blocks[...end])
            } else {
                stable = [system]
            }
        } else if instructions == nil, let messages = root["messages"] {
            let rows = try JSONByteScanner.elements(bytes, from: messages.lowerBound)
            if root["input"] == nil { chatItems = rows }
            if let first = rows.first, let role = try members(first)["role"],
               ["system", "developer"].contains((try? JSONSerialization.jsonObject(with: slice(role), options: .fragmentsAllowed)) as? String ?? "") {
                stable = [first]
            }
        }
        let stableHash = instructions == nil ? digest(stable.map(slice)) : prefix.stablePrefixFingerprintSHA256
        let toolsHash = digest([tools])
        let items = try chatItems ?? (root["input"] ?? root["messages"]).map {
            try JSONByteScanner.elements(bytes, from: $0.lowerBound)
        } ?? []
        let wireItems = items.prefix(2_000).map { JSONValue.string(digest([slice($0)], prefixBytes: 6)) }
        var running = SHA256()
        var ladder: [JSONValue] = []
        var at = 0
        while at < bytes.count {
            let end = min(at + 16_384, bytes.count)
            running.update(data: slice(at..<end))
            var rung = running
            ladder.append(.string(SHA256Hex.encode(rung.finalize(), prefixBytes: 6)))
            at = end
        }
        let order = root.sorted { $0.value.lowerBound < $1.value.lowerBound }
        let settings = order.filter { !["input", "messages", "tools", "instructions", "system"].contains($0.key) }
        let effort = try root["reasoning"].flatMap { try members($0)["effort"] } ?? root["reasoning_effort"]
        let effortSent = effort.flatMap { (try? JSONSerialization.jsonObject(with: slice($0), options: .fragmentsAllowed)) as? String }
        var receipt: [String: JSONValue] = [
            "wireItemDigests": .array(wireItems),
            "wireByteLadder": .array(ladder),
            "wireMemberOrder": .array(order.map { .string($0.key + "@" + String($0.value.lowerBound)) }),
            "wireSettingsSHA256": .string(digest(settings.map { Data($0.key.utf8) + slice($0.value) })),
            "component.toolsSHA256": .string(toolsHash),
            "tools.wireSchemaBytes": .int(Int64(tools.count)),
            "prefixFingerprintSHA256": .string(digest(
                [Data(stableHash.utf8), Data(toolsHash.utf8)]
                    + prefix.prefixMessageDigests.map { Data($0.utf8) }
            )),
        ]
        receipt["component.stablePrefixSHA256"] = stableHash.isEmpty ? nil : .string(stableHash)
        receipt["component.responsesInstructionsSHA256"] = instructions.map { JSONValue.string(digest([slice($0)])) }
        receipt["reasoningEffortSent"] = effortSent.map(JSONValue.string)
        if let tier = root["service_tier"],
           let value = try? JSONSerialization.jsonObject(with: slice(tier), options: .fragmentsAllowed) as? String,
           SERVICE_TIER_OPTIONS.contains(value) {
            receipt["serviceTierSent"] = .string(value)
        }
        return receipt
    }

    private static func digest(_ parts: [Data], prefixBytes: Int = SHA256.Digest.byteCount) -> String {
        var hash = SHA256()
        for part in parts {
            hash.update(data: Data("\(part.count):".utf8))
            hash.update(data: part)
        }
        return SHA256Hex.encode(hash.finalize(), prefixBytes: prefixBytes)
    }
}
