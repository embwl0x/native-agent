import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `WireBody.swift` | Encode the sorted request once. Compare settings, system, tools and item digests without cache marks in memory and record the first difference |

enum WireBody {
    struct Receipt: Sendable {
        let bytes: Int
        fileprivate let stable: String?
        fileprivate let tools: String
        fileprivate let items: [String]
        fileprivate let facts: [String: JSONValue]
        fileprivate static let instructions = "component.responsesInstructionsSHA256"

        func parting(from last: Receipt) -> JSONValue? {
            let settings: JSONValue? = facts["wireSettingsSHA256"] == last.facts["wireSettingsSHA256"] ? nil : .bool(true)
            let part: [String: JSONValue]
            if tools != last.tools { part = ["part": .string("tools")] }
            else if stable != last.stable || facts[Self.instructions] != last.facts[Self.instructions] { part = ["part": .string("system")] }
            else {
                guard !items.isEmpty else { return nil }
                let same = zip(items, last.items).prefix { $0 == $1 }.count
                part = ["part": .string(same == last.items.count ? "end" : "messages"), "index": .int(Int64(same)),
                        "count": .int(Int64(items.count)), "before": .int(Int64(last.items.count))]
            }
            return .object(part.merging(settings.map { ["settings": $0] } ?? [:]) { part, _ in part })
        }

        func payload(prefix: ConversationPrefixTelemetrySnapshot) -> [String: JSONValue] {
            var payload = facts
            let stable = stable ?? prefix.stablePrefixFingerprintSHA256
            payload["component.stablePrefixSHA256"] = stable.isEmpty ? nil : .string(stable)
            payload["prefixFingerprintSHA256"] = .string(WireBody.digest(
                [Data(stable.utf8), Data(tools.utf8)] + prefix.prefixMessageDigests.map { Data($0.utf8) }))
            return payload
        }
    }

    struct Block {
        let bytes: Data
        let text: String?
        var control: [String: Any]?

        init(_ object: [String: Any]) throws {
            bytes = try WireBody.fragment(object)
            text = object["type"] as? String == "text" ? object["text"] as? String : nil
        }

        init(image format: ConversationWire.Format, media: String, base64: String, call: LLMCall,
             object: @autoclosure () throws -> [String: Any]) throws {
            func encode() throws -> Data { try WireBody.fragment(object()) }
            if let wire = call[ConversationWire.self] {
                bytes = try wire.image(format, media: media, base64: base64, encode: encode)
            } else { bytes = try encode() }
            text = nil
        }
    }

    private struct Writer {
        private(set) var data = Data()
        private(set) var marks: [Int: Range<Int>] = [:]

        mutating func writeItem(_ item: Any) throws -> Range<Int> {
            guard var row = item as? [String: Any], let blocks = row.removeValue(forKey: "content") as? [Block],
                  !blocks.isEmpty else { return write(try WireBody.fragment(item)) }
            let start = data.count
            write("{\"content\":[")
            for (index, block) in blocks.enumerated() {
                if index > 0 { write(",") }
                if let control = block.control {
                    write("{")
                    let mark = data.count
                    write("\"cache_control\":")
                    _ = write(try WireBody.fragment(control))
                    write(",")
                    marks[start] = mark..<data.count
                    _ = write(block.bytes.dropFirst())
                } else { _ = write(block.bytes) }
            }
            write("],")
            _ = write(try WireBody.fragment(row).dropFirst())
            return start..<data.count
        }

        mutating func write(_ bytes: Data) -> Range<Int> {
            let start = data.count
            data.append(bytes)
            return start..<data.count
        }

        mutating func write(_ text: String) { _ = write(Data(text.utf8)) }
    }

    static func encode(_ body: [String: Any]) throws -> Data {
        var writer = Writer()
        var values: [String: Range<Int>] = [:], items: [String: [Range<Int>]] = [:]
        let skeleton = try JSONSerialization.data(withJSONObject: body.mapValues { _ in 0 }, options: [.sortedKeys])
        let order = try JSONByteScanner.members(Array(skeleton), from: 0).members.map(\.key)
        writer.write("{")
        for (index, key) in order.enumerated() {
            guard let value = body[key] else { continue }
            if index > 0 { writer.write(",") }
            _ = writer.write(try WireBody.fragment(key))
            writer.write(":")
            guard ["input", "messages", "system"].contains(key), let rows = value as? [Any] else {
                values[key] = writer.write(try WireBody.fragment(value))
                continue
            }
            let start = writer.data.count
            writer.write("[")
            var held: [Range<Int>] = []
            for (row, item) in rows.enumerated() {
                if row > 0 { writer.write(",") }
                held.append(try writer.writeItem(item))
            }
            writer.write("]")
            values[key] = start..<writer.data.count
            items[key] = held
        }
        writer.write("}")
        if let recorded = LLMCallTraceRecorder.requestRecorded {
            let taken = receipt(body, data: writer.data, order: order, values: values, items: items, marks: writer.marks)
            recorded.withLock { $0.wire = taken }
        }
        return writer.data
    }

    private static func fragment(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }

    private static func receipt(_ body: [String: Any], data: Data, order: [String], values: [String: Range<Int>],
                                items: [String: [Range<Int>]], marks: [Int: Range<Int>]) -> Receipt {
        let instructions = values["system"] == nil ? values["instructions"] : nil
        var stable: [Range<Int>] = []
        if let system = values["system"] {
            let blocks = body["system"] as? [[String: Any]] ?? []
            if let end = blocks.lastIndex(where: { $0["cache_control"] != nil }) { stable = Array((items["system"] ?? []).prefix(end + 1)) }
            else { stable = [system] }
        } else if instructions == nil, let first = items["messages"]?.first,
                  let role = (body["messages"] as? [[String: Any]])?.first?["role"] as? String, ["system", "developer"].contains(role) {
            stable = [first]
        }
        let tools = values["tools"].map { data[$0] } ?? Data()
        let toolsHash = digest([tools])
        let settings = order.filter { !["input", "messages", "tools", "instructions", "system"].contains($0) }
        let sent = (items["input"] ?? items["messages"] ?? []).map { range in
            guard let mark = marks[range.lowerBound] else { return digest([data[range]], prefixBytes: 6) }
            var hash = SHA256()
            hash.update(data: Data("\(range.count - mark.count):".utf8))
            hash.update(data: data[range.lowerBound..<mark.lowerBound])
            hash.update(data: data[mark.upperBound..<range.upperBound])
            return SHA256Hex.encode(hash.finalize().prefix(6))
        }
        var facts: [String: JSONValue] = [
            "wireSettingsSHA256": .string(digest(settings.compactMap { key in values[key].map { Data(key.utf8) + data[$0] } })),
            "component.toolsSHA256": .string(toolsHash),
            "tools.wireSchemaBytes": .int(Int64(tools.count)),
        ]
        facts[Receipt.instructions] = instructions.map { JSONValue.string(digest([data[$0]])) }
        facts["reasoningEffortSent"] = ((body["reasoning"] as? [String: Any])?["effort"] as? String ?? body["reasoning_effort"] as? String)
            .map(JSONValue.string)
        if let tier = body["service_tier"] as? String, SERVICE_TIER_OPTIONS.contains(tier) { facts["serviceTierSent"] = .string(tier) }
        return Receipt(bytes: data.count, stable: instructions == nil ? digest(stable.map { data[$0] }) : nil, tools: toolsHash, items: sent, facts: facts)
    }

    fileprivate static func digest(_ parts: [Data], prefixBytes: Int = SHA256.Digest.byteCount) -> String {
        var hash = SHA256()
        for part in parts {
            hash.update(data: Data("\(part.count):".utf8))
            hash.update(data: part)
        }
        return SHA256Hex.encode(hash.finalize().prefix(prefixBytes))
    }
}
