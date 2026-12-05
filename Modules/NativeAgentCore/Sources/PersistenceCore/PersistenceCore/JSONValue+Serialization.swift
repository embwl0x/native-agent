import NativeAgentShared
import Foundation
// Blueprint: | `JSONValue+Serialization.swift` | Encode canonical JSON bytes, escaping and serialized digests |

extension JSONValue {
    /// Serialize to a UTF-8 string matching Python's `json.dumps(v, sort_keys=True, ensure_ascii=True)`. When `pretty` is true, matches `indent=2` formatting
    /// (separators default to `(',', ': ')` with indent); otherwise compact mode uses `(', ', ': ')`.
    public func serialize(pretty: Bool) throws(PersistenceCoreError) -> String {
        try String(decoding: encodedBytes(pretty: pretty), as: UTF8.self)
    }

    public func serializedData(pretty: Bool) throws(PersistenceCoreError) -> Data {
        try Data(encodedBytes(pretty: pretty))
    }

    private func encodedBytes(pretty: Bool) throws(PersistenceCoreError) -> [UInt8] {
        var out: [UInt8] = []
        try encode(into: &out, pretty: pretty, indentLevel: 0, path: "")
        return out
    }

    package func serializedSHA256() throws(PersistenceCoreError) -> String {
        SHA256Hex.of(try serializedData(pretty: false))
    }

    private func encode(into out: inout [UInt8], pretty: Bool, indentLevel: Int, path: String) throws(PersistenceCoreError) {
        switch self {
        case .null:
            out.append(contentsOf: "null".utf8)
        case .bool(let b):
            out.append(contentsOf: (b ? "true" : "false").utf8)
        case .int(let i):
            out.append(contentsOf: String(i).utf8)
        case .double(let d):
            if d.isNaN || d.isInfinite {
                throw PersistenceCoreError.nonFiniteFloat(d, path: path)
            }
            out.append(contentsOf: String(d).utf8)
        case .string(let s):
            JSONValue.encodeString(s, into: &out)
        case .array(let arr):
            if arr.isEmpty { out.append(contentsOf: "[]".utf8); return }
            let inner = pretty ? String(repeating: " ", count: (indentLevel + 1) * 2) : ""
            out.append(contentsOf: (pretty ? "[\n" : "[").utf8)
            for (idx, v) in arr.enumerated() {
                if idx > 0 { out.append(contentsOf: (pretty ? ",\n" : ", ").utf8) }
                out.append(contentsOf: inner.utf8)
                try v.encode(into: &out, pretty: pretty, indentLevel: pretty ? indentLevel + 1 : 0, path: "\(path)[\(idx)]")
            }
            if pretty { out.append(contentsOf: ("\n" + String(repeating: " ", count: indentLevel * 2)).utf8) }
            out.append(93)
        case .object(let dict):
            if dict.isEmpty { out.append(contentsOf: "{}".utf8); return }
            // UTF-8 order matches Python's Unicode code-point key order; Swift's normalized comparison diverges for non-ASCII keys.
            let keys = dict.keys.sorted { lhs, rhs in
                lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
            }
            let inner = pretty ? String(repeating: " ", count: (indentLevel + 1) * 2) : ""
            out.append(contentsOf: (pretty ? "{\n" : "{").utf8)
            for (idx, k) in keys.enumerated() {
                if idx > 0 { out.append(contentsOf: (pretty ? ",\n" : ", ").utf8) }
                out.append(contentsOf: inner.utf8)
                JSONValue.encodeString(k, into: &out)
                out.append(contentsOf: ": ".utf8)
                let childPath = path.isEmpty ? k : "\(path).\(k)"
                try dict[k]!.encode(into: &out, pretty: pretty, indentLevel: pretty ? indentLevel + 1 : 0, path: childPath)
            }
            if pretty { out.append(contentsOf: ("\n" + String(repeating: " ", count: indentLevel * 2)).utf8) }
            out.append(125)
        }
    }

    package static func encodeString(_ s: String, into out: inout String) {
        var bytes: [UInt8] = []
        encodeString(s, into: &bytes)
        out += String(decoding: bytes, as: UTF8.self)
    }

    private static func encodeString(_ s: String, into out: inout [UInt8]) {
        let hex: InlineArray<16, UInt8> = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 97, 98, 99, 100, 101, 102]
        func escape(_ unit: UInt32, into out: inout [UInt8]) {
            out.append(contentsOf: [92, 117])
            for shift in stride(from: 12, through: 0, by: -4) {
                out.append(hex[Int(unit >> shift & 15)])
            }
        }

        out.append(34)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 34, 92: out.append(contentsOf: [92, UInt8(scalar.value)])
            case 8: out.append(contentsOf: [92, 98])
            case 9: out.append(contentsOf: [92, 116])
            case 10: out.append(contentsOf: [92, 110])
            case 12: out.append(contentsOf: [92, 102])
            case 13: out.append(contentsOf: [92, 114])
            case 32..<127: out.append(UInt8(scalar.value))
            case 0...0xffff: escape(scalar.value, into: &out)
            default:
                let offset = scalar.value - 0x10000
                escape(0xd800 + (offset >> 10), into: &out)
                escape(0xdc00 + (offset & 0x3ff), into: &out)
            }
        }
        out.append(34)
    }
}
