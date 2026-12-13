import Foundation
// Blueprint: | `PartFace+Binding.swift` | Binding by name: a composition field's path into its view's reads (`reads.<name>.<key>…`, one `[]` taking each element of a list) bounded before it is split and refused with its shape (a refusal never echoes the path; a miss echoes it clipped to 60 UTF-8 bytes), resolved to the value there or to why it is not there, a list's fields all taken from one list (its first rows only, each element's missing key or wrong kind named with its row), each bound field marked stale with the last time its read confirmed its answer, and a bound field that does not resolve left empty, never guessed |

extension PartFace {
    public struct Binder: Sendable {
        public struct Path: Sendable, Equatable {
            public let read: String
            public let head: [String]
            public let each: [String]?
        }

        public struct Refusal: Error, Sendable {
            public let words: String
        }

        public static let shape = "A bind maps a field to a path into the view's reads: reads.<read name>.<key>…, such as "
            + "reads.cpu.value.percent (the cpu read's answer, its percent); a number steps into a list (reads.disks.value.0.free), "
            + "and a list field takes each element of a list with [] after its key (reads.log.value.items[].title)."
        public static let pathLimit = 200

        static let excerptBytes = 60

        static func excerpt(_ text: String) -> String {
            guard text.utf8.count > excerptBytes else { return text }
            var bytes = 0
            var kept = String.UnicodeScalarView()
            for scalar in text.unicodeScalars {
                bytes += scalar.utf8.count
                guard bytes <= excerptBytes else { break }
                kept.append(scalar)
            }
            return String(kept) + "…"
        }

        public static func parse(_ text: String, list: Bool) -> Result<Path, Refusal> {
            func refused(_ words: String) -> Result<Path, Refusal> { .failure(Refusal(words: words)) }
            guard text.utf8.count <= pathLimit, !text.contains(where: { $0.isWhitespace }) else {
                return refused("it is no path: one line of at most \(pathLimit) characters with no spaces. " + shape)
            }
            let segments = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard segments.count >= 3, segments.count <= 16, segments[0] == "reads", !segments[1].isEmpty,
                  !segments.dropFirst(2).contains(where: \.isEmpty) else {
                return refused("it is no path. " + shape)
            }
            var head: [String] = []
            var each: [String]?
            for segment in segments.dropFirst(2) {
                if segment.hasSuffix("[]") {
                    guard each == nil else { return refused("it takes each element twice; a path holds one []. " + shape) }
                    let key = String(segment.dropLast(2))
                    guard !key.contains("[") && !key.contains("]") else { return refused("it is no path. " + shape) }
                    if !key.isEmpty { head.append(key) }
                    each = []
                } else {
                    guard !segment.contains("[") && !segment.contains("]") else { return refused("it is no path. " + shape) }
                    if each != nil { each?.append(segment) } else { head.append(segment) }
                }
            }
            if list, each == nil {
                return refused("it names one value, but this field takes a list: put [] after the list's key, such as reads.log.value.items[].title.")
            }
            if !list, each != nil {
                return refused("it takes each element of a list, but this field takes one value: name it without [].")
            }
            return .success(Path(read: segments[1], head: head, each: each))
        }

        let reads: [String: Value]
        public private(set) var unbound: [String] = []
        var stale: [String: String] = [:]
        var place = ""

        public init(reads: Value?) {
            if case .object(let named)? = reads { self.reads = named } else { self.reads = [:] }
        }

        mutating func at(_ place: String) { self.place = place }

        mutating func freshness() -> [String: String]? {
            defer { stale = [:] }
            return stale.isEmpty ? nil : stale
        }

        mutating func missed(_ field: String, _ path: String, _ why: String) {
            unbound.append(place + " " + field + " (" + Self.excerpt(path) + "): " + why)
        }

        mutating func one(_ field: String, _ path: String) -> Value? {
            switch Self.parse(path, list: false) {
            case .failure(let refusal): missed(field, path, refusal.words); return nil
            case .success(let parsed):
                guard let found = walk(parsed.head, of: parsed.read, path: path, field: field) else { return nil }
                guard found.value != Value.null else { missed(field, path, found.said + " is empty"); return nil }
                return found.value
            }
        }

        mutating func rows(_ bind: [String: String], limit: Int) -> [[String: Value]]? {
            var columns: [(field: String, path: String, each: [String])] = []
            var source: Path?
            for field in bind.keys.sorted() {
                guard let path = bind[field] else { continue }
                switch Self.parse(path, list: true) {
                case .failure(let refusal): missed(field, path, refusal.words); return nil
                case .success(let parsed):
                    if let source, source.read != parsed.read || source.head != parsed.head {
                        missed(field, path, "it takes a different list from the other fields; every field of a list binds into one list")
                        return nil
                    }
                    source = parsed
                    columns.append((field: field, path: path, each: parsed.each ?? []))
                }
            }
            guard let list = source, let first = columns.first else { return [] }
            guard let found = walk(list.head, of: list.read, path: first.path, field: first.field) else { return nil }
            guard case .array(let items) = found.value else { missed(first.field, first.path, found.said + " is no list"); return nil }
            if let when = stale[first.field] { for column in columns { stale[column.field] = when } }
            let place = self.place
            var rows: [[String: Value]] = []
            for (index, item) in items.prefix(limit).enumerated() {
                at(place + " row \(index + 1)")
                var row: [String: Value] = [:]
                for column in columns {
                    var reached = item
                    var said = found.said + ".\(index)"
                    var gap: String?
                    for key in column.each {
                        guard let next = Self.step(reached, key) else { gap = key; break }
                        reached = next
                        said += "." + key
                    }
                    if let gap { missed(column.field, column.path, said + " has no " + gap) }
                    else if reached == Value.null { missed(column.field, column.path, said + " is empty") }
                    else { row[column.field] = reached }
                }
                rows.append(row)
            }
            at(place)
            return rows
        }

        mutating func number(_ field: String, _ path: String, from value: Value?) -> Double? {
            guard let value else { return nil }
            guard let amount = Self.number(value) else { missed(field, path, "the value there is no number"); return nil }
            return amount
        }

        mutating func figure(_ field: String, _ path: String, from value: Value?) -> Value? {
            guard let value else { return nil }
            guard let shown = Self.figure(value) else { missed(field, path, "the value there is no number or words"); return nil }
            return shown
        }

        mutating func words(_ field: String, _ path: String, from value: Value?, limit: Int) -> String? {
            guard let value else { return nil }
            guard let said = Self.words(value, limit: limit) else { missed(field, path, "the value there is no words"); return nil }
            return said
        }

        mutating func number(_ field: String, _ path: String) -> Double? { number(field, path, from: one(field, path)) }

        mutating func figure(_ field: String, _ path: String) -> Value? { figure(field, path, from: one(field, path)) }

        mutating func words(_ field: String, _ path: String, limit: Int) -> String? {
            words(field, path, from: one(field, path), limit: limit)
        }

        private mutating func walk(_ keys: [String], of name: String, path: String, field: String) -> (value: Value, said: String)? {
            guard case .object(let entry)? = reads[name] else {
                let known = reads.keys.sorted()
                missed(field, path, "no read named \(name) has answered in this view"
                    + (known.isEmpty ? "; none has" : "; its reads are " + known.joined(separator: ", ")))
                return nil
            }
            if entry["stale"] == .bool(true) { stale[field] = (entry["confirmed"] ?? entry["at"])?.stringValue ?? "" }
            if keys.first == "value", entry["value"] == nil || entry["value"] == Value.null {
                if let error = entry["error"]?.stringValue {
                    missed(field, path, "\(name) has no answer: its read failed (\(error))")
                } else { missed(field, path, "\(name) has no answer yet") }
                return nil
            }
            var at: Value = .object(entry)
            var said = "reads." + name
            for key in keys {
                guard let next = Self.step(at, key) else {
                    missed(field, path, said + (Int(key) != nil ? " has no element \(key)" : " has no \(key)"))
                    return nil
                }
                at = next
                said += "." + key
            }
            return (value: at, said: said)
        }

        static func step(_ value: Value, _ key: String) -> Value? {
            switch value {
            case .object(let fields): return fields[key]
            case .array(let items):
                guard let index = Int(key), items.indices.contains(index) else { return nil }
                return items[index]
            default: return nil
            }
        }

        static func number(_ value: Value) -> Double? {
            guard let number = value.doubleValue, number.isFinite else { return nil }
            return number
        }

        static func figure(_ value: Value) -> Value? {
            if let amount = number(value) { return .double(amount) }
            return words(value, limit: Stat.valueLimit).map(Value.string)
        }

        static func words(_ value: Value, limit: Int) -> String? {
            switch value {
            case .string(let text):
                let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { return nil }
                return line.count <= limit ? line : String(line.prefix(limit - 1)) + "…"
            case .int, .double: return number(value).map { PartFace.figure($0, digits: nil) }
            case .bool(let on): return on ? "Yes" : "No"
            default: return nil
            }
        }
    }
}
