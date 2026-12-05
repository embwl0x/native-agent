import CoreFoundation
import Foundation
// Blueprint: | `JSONValue.swift` | Parse exact JSON bytes and project JSON values and Codable shapes |


public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue {
    /// Sorted object leaves and indexed array leaves; empty containers are leaves. False means the collected prefix is incomplete at the caller's bounds.
    @discardableResult
    package func leaves(prefix: String = "", into out: inout [(path: String, value: JSONValue)],
                        limit: Int, depthLimit: Int = .max, depth: Int = 0) -> Bool {
        guard out.count < limit, depth < depthLimit else { return false }
        switch self {
        case .object(let fields) where !fields.isEmpty:
            for (key, child) in fields.sorted(by: { $0.key < $1.key }) {
                guard child.leaves(prefix: prefix + "/" + Self.escapedPointerComponent(key), into: &out,
                                   limit: limit, depthLimit: depthLimit, depth: depth + 1) else { return false }
            }
        case .array(let values) where !values.isEmpty:
            for (index, child) in values.enumerated() {
                guard child.leaves(prefix: prefix + "/" + String(index), into: &out,
                                   limit: limit, depthLimit: depthLimit, depth: depth + 1) else { return false }
            }
        default: out.append((path: prefix, value: self))
        }
        return true
    }

    package static func escapedPointerComponent(_ key: String) -> String {
        key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }

    package func replacing(at path: ArraySlice<String>, with leaf: JSONValue) -> JSONValue? {
        guard let head = path.first else { return leaf }
        switch self {
        case .object(var fields):
            guard let child = fields[head], let next = child.replacing(at: path.dropFirst(), with: leaf) else { return nil }
            fields[head] = next
            return .object(fields)
        case .array(var values):
            guard let index = Int(head), values.indices.contains(index),
                  let next = values[index].replacing(at: path.dropFirst(), with: leaf) else { return nil }
            values[index] = next
            return .array(values)
        default: return nil
        }
    }

    public var isTruthy: Bool {
        switch self {
        case .null: return false
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let value): return !value.isEmpty
        case .array(let value): return !value.isEmpty
        case .object(let value): return !value.isEmpty
        }
    }

    public var stringFields: [String: String] {
        guard case .object(let fields) = self else { return [:] }
        return fields.compactMapValues { value in
            guard case .string(let text) = value else { return nil }
            return text
        }
    }

    public static func fromEncodable<T: Encodable>(_ value: T) throws -> JSONValue {
        try parse(JSONEncoder().encode(value))
    }

    package func mapStrings(_ transform: (String) -> String) -> JSONValue {
        switch self {
        case .string(let string):
            return .string(transform(string))
        case .array(let items):
            return .array(items.map { $0.mapStrings(transform) })
        case .object(let object):
            return .object(object.mapValues { $0.mapStrings(transform) })
        default:
            return self
        }
    }

    /// Decode the first balanced object/array candidate matching this job's type. Candidates may nest inside the other container kind, never their own. Quoted
    /// brackets and escapes are data.
    public static func decodeCompletion<T: Decodable>(_ text: String, as type: T.Type) throws -> T {
        var stack: [(start: String.Index, close: Character)] = []
        var spans: [Range<String.Index>] = []
        var inString = false
        var escaped = false
        for i in text.indices {
            let c = text[i]
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
            } else if c == "\"", !stack.isEmpty {
                inString = true
            } else if c == "[" || c == "{" {
                stack.append((i, c == "[" ? "]" : "}"))
            } else if c == "]" || c == "}" {
                if let open = stack.last, open.close == c {
                    if !stack.dropLast().contains(where: { $0.close == c }) {
                        spans.append(open.start..<text.index(after: i))
                    }
                    stack.removeLast()
                } else { stack.removeAll() }
            }
        }
        var failure: Error = CocoaError(.coderInvalidValue)
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            do { return try JSONDecoder().decode(type, from: Data(text[span].utf8)) }
            catch { failure = error }
        }
        throw failure
    }

    public static func parse(_ data: Data) throws(CocoaError) -> JSONValue {
        let bytes = data.span
        let width: Int
        let bigEndian: Bool
        if bytes.count >= 4, bytes[0] == 0, bytes[1] == 0 {
            (width, bigEndian) = (4, true)
        } else if bytes.count >= 4, bytes[2] == 0, bytes[3] == 0 {
            (width, bigEndian) = (4, false)
        } else if bytes.count >= 2, bytes[0] == 0 || (bytes[0] == 0xfe && bytes[1] == 0xff) {
            (width, bigEndian) = (2, true)
        } else if bytes.count >= 2, bytes[1] == 0 || (bytes[0] == 0xff && bytes[1] == 0xfe) {
            (width, bigEndian) = (2, false)
        } else {
            return try parseUTF8(data.bytes)
        }
        guard bytes.count.isMultiple(of: width) else { throw CocoaError(.propertyListReadCorrupt) }
        var utf8: [UInt8] = []
        var high: UInt32?
        for offset in stride(from: 0, to: bytes.count, by: width) {
            var code: UInt32 = 0
            for i in 0..<width {
                code = (code << 8) | UInt32(bytes[offset + (bigEndian ? i : width - i - 1)])
            }
            if width == 2, let previous = high {
                guard (0xdc00...0xdfff).contains(code) else { throw CocoaError(.propertyListReadCorrupt) }
                code = 0x10000 + ((previous - 0xd800) << 10) + (code - 0xdc00)
                high = nil
            } else if width == 2, (0xd800...0xdbff).contains(code) {
                high = code
                continue
            }
            guard let scalar = Unicode.Scalar(code) else { throw CocoaError(.propertyListReadCorrupt) }
            utf8.append(contentsOf: scalar.utf8)
        }
        guard high == nil else { throw CocoaError(.propertyListReadCorrupt) }
        return try parseUTF8(utf8.span.bytes)
    }

    package static func parseUTF8(_ bytes: RawSpan) throws(CocoaError) -> JSONValue {
        var reader = JSONByteReader()
        return try reader.document(bytes)
    }

    public init(fromFoundation any: Any) {
        self = JSONValue.convert(any)
    }

    public var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return NSNumber(value: value)
        case .int(let value): return NSNumber(value: value)
        case .double(let value): return NSNumber(value: value)
        case .string(let value): return value
        case .array(let values): return values.map { $0.foundationObject }
        case .object(let values): return values.mapValues { $0.foundationObject }
        }
    }

    private static func convert(_ any: Any) -> JSONValue {
        if any is NSNull { return .null }
        if let n = any as? NSNumber {
            // CFBoolean bridges as NSNumber with objCType c; compare the canonical Boolean objects to distinguish it.
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return .bool(n.boolValue)
            }
            let cType = CFNumberGetType(n as CFNumber)
            switch cType {
            case .float32Type, .float64Type, .cgFloatType, .doubleType, .floatType:
                return .double(n.doubleValue)
            default:
                if let value = n as? Int64 { return .int(value) }
                return .double(n.doubleValue)
            }
        }
        if let s = any as? String { return .string(s) }
        if let arr = any as? [Any] { return .array(arr.map(convert)) }
        if let dict = any as? [String: Any] {
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = convert(v) }
            return .object(out)
        }
        return .null
    }
}

private struct JSONByteReader {
    var index = 0

    func byte(_ bytes: RawSpan) -> UInt8? {
        index < bytes.byteCount ? bytes[index] : nil
    }
    var invalid: CocoaError { CocoaError(.propertyListReadCorrupt) }

    func decodeUTF8(_ bytes: RawSpan) throws(CocoaError) -> String {
        let units = Span<UInt8>(viewing: bytes)
        guard let valid = try? UTF8Span(validating: units) else { throw invalid }
        return String(copying: valid)
    }

    mutating func take(_ bytes: RawSpan, _ expected: UInt8) -> Bool {
        guard byte(bytes) == expected else { return false }
        index += 1
        return true
    }

    mutating func space(_ bytes: RawSpan) {
        while let byte = byte(bytes), byte == 32 || byte == 9 || byte == 10 || byte == 13 { index += 1 }
    }

    mutating func document(_ bytes: RawSpan) throws(CocoaError) -> JSONValue {
        if take(bytes, 0xef) { guard take(bytes, 0xbb), take(bytes, 0xbf) else { throw invalid } }
        let result = try value(bytes, depth: 0)
        space(bytes)
        guard byte(bytes) == nil else { throw invalid }
        return result
    }

    mutating func value(_ bytes: RawSpan, depth: Int) throws(CocoaError) -> JSONValue {
        space(bytes)
        switch byte(bytes) {
        case 34: return .string(try string(bytes))
        case 110: return try literal(bytes, "null", value: .null)
        case 116: return try literal(bytes, "true", value: .bool(true))
        case 102: return try literal(bytes, "false", value: .bool(false))
        case 91:
            guard depth < 512 else { throw invalid }
            index += 1
            space(bytes)
            var values: [JSONValue] = []
            while !take(bytes, 93) {
                values.append(try value(bytes, depth: depth + 1))
                space(bytes)
                if take(bytes, 93) { break }
                guard take(bytes, 44) else { throw invalid }
                space(bytes)
            }
            return .array(values)
        case 123:
            guard depth < 512 else { throw invalid }
            index += 1
            space(bytes)
            var fields: [String: JSONValue] = [:]
            while !take(bytes, 125) {
                let key = try string(bytes)
                space(bytes)
                guard take(bytes, 58) else { throw invalid }
                fields[key] = try value(bytes, depth: depth + 1)
                space(bytes)
                if take(bytes, 125) { break }
                guard take(bytes, 44) else { throw invalid }
                space(bytes)
            }
            return .object(fields)
        default: return try number(bytes)
        }
    }

    mutating func literal(_ bytes: RawSpan, _ spelling: String, value: JSONValue) throws(CocoaError) -> JSONValue {
        for character in spelling.utf8 {
            guard take(bytes, character) else { throw invalid }
        }
        return value
    }

    mutating func digits(_ bytes: RawSpan) -> Bool {
        let start = index
        while let byte = byte(bytes), (48...57).contains(byte) { index += 1 }
        return index > start
    }

    mutating func number(_ bytes: RawSpan) throws(CocoaError) -> JSONValue {
        let start = index
        _ = take(bytes, 45)
        if !take(bytes, 48) { guard digits(bytes) else { throw invalid } }
        var integral = true
        if take(bytes, 46) {
            integral = false
            guard digits(bytes) else { throw invalid }
        }
        if take(bytes, 69) || take(bytes, 101) {
            integral = false
            if !take(bytes, 43) { _ = take(bytes, 45) }
            guard digits(bytes) else { throw invalid }
        }
        let token = try decodeUTF8(bytes.extracting(start..<index))
        if integral, let exact = Int64(token) { return .int(exact) }
        guard let number = Double(token), number.isFinite else { throw invalid }
        return .double(number)
    }

    mutating func hexQuad(_ bytes: RawSpan) throws(CocoaError) -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let byte = byte(bytes) else { throw invalid }
            switch byte {
            case 48...57: value = value * 16 + UInt32(byte - 48)
            case 65...70: value = value * 16 + UInt32(byte - 55)
            case 97...102: value = value * 16 + UInt32(byte - 87)
            default: throw invalid
            }
            index += 1
        }
        return value
    }

    mutating func string(_ bytes: RawSpan) throws(CocoaError) -> String {
        guard take(bytes, 34) else { throw invalid }
        var result = ""
        while true {
            let start = index
            while let byte = byte(bytes), byte >= 32, byte != 34, byte != 92 { index += 1 }
            result += try decodeUTF8(bytes.extracting(start..<index))
            if take(bytes, 34) { return result }
            guard take(bytes, 92), let escaped = byte(bytes) else { throw invalid }
            index += 1
            switch escaped {
            case 34, 47, 92: result.unicodeScalars.append(Unicode.Scalar(escaped))
            case 98: result += "\u{8}"
            case 102: result += "\u{c}"
            case 110: result += "\n"
            case 114: result += "\r"
            case 116: result += "\t"
            case 117:
                var scalar = try hexQuad(bytes)
                if (0xd800...0xdbff).contains(scalar) {
                    guard take(bytes, 92), take(bytes, 117) else { throw invalid }
                    let low = try hexQuad(bytes)
                    guard (0xdc00...0xdfff).contains(low) else { throw invalid }
                    scalar = 0x10000 + ((scalar - 0xd800) << 10) + (low - 0xdc00)
                }
                guard let decoded = Unicode.Scalar(scalar) else { throw invalid }
                result.unicodeScalars.append(decoded)
            default: throw invalid
            }
        }
    }
}


/// Codable preserves shape, not canonical bytes; byte-sensitive writes must use serializedData to match Python exactly.
extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let i = try? c.decode(Int64.self) { self = .int(i); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
        throw DecodingError.dataCorruptedError(
            in: c, debugDescription: "JSONValue: no matching case"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}
