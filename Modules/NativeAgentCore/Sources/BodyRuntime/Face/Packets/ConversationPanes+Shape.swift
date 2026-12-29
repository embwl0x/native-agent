import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Shape.swift` | The face of a view that was given only what it shows, composed on the CPU by the answer's shape (`composed`): the owner's own face where the app draws one, its acts gone while its source does not answer, a file, web address or piece as its own pixels with when it last changed, one number as a figure that traces its past, items with a time as a timeline, other items as a table, long words as a document, and anything else as its fields; its tone only where the answer itself states how it stands |

extension ConversationPanes {
    static func composed(_ pane: Pane, answer: JSONValue?) -> Projection {
        guard let subject = pane.subject else { return Projection(face: .null, reads: nil) }
        let outcome = pane.results[Subject.name]
        if let drawn = outcome?.drawn {
            var owned = drawn.face
            owned = PartFace(title: owned.title, line: drawn.line, tone: drawn.tone, sections: owned.sections, detail: owned.detail, columns: owned.columns)
            if outcome?.error != nil { owned = still(owned) }
            let packet = (try? JSONEncoder().encode(still(owned))).flatMap { try? JSONValue.parse($0) }
            return Projection(face: packet ?? .object(["sections": .array([])]), reads: nil, owned: owned)
        }
        if case .source(let src) = subject.thing { return Projection(face: Shape.source(src), reads: nil) }
        guard let answer, outcome?.value != nil else {
            return Projection(face: Shape.face(title: nil, sections: [Shape.rows([["title": .string("I couldn\u{2019}t read this"),
                                                                                "detail": .string(outcome?.error ?? "It has not answered yet.")]])]), reads: nil)
        }
        if case .file(let path) = subject.thing { return Projection(face: Shape.file(path, answer), reads: nil) }
        return Projection(face: Shape.face(of: answer), reads: nil)
    }

    enum Shape {
        static let times = ["at", "time", "date", "timestamp", "updated_at", "updatedAt", "created_at", "createdAt", "started_at", "startedAt", "ts"]
        static let names = ["title", "name", "label", "words", "summary", "subject", "text", "message", "content"]
        static let figures = ["value", "state", "status", "count", "size", "detail"]
        static let states = ["tone", "state", "status"]
        static let texts: Set<String> = ["content", "text", "body"]
        static let unsaid: Set<String> = ["status", "page", "item", "resolved", "version", "title", "page_actions", "item_reads", "guides", "effects"]
        static let most = 40
        static let cell = 80
        static let long = 200
        static let documentBytes = 16_000

        static func face(title: String?, line: String? = nil, tone: PartFace.Tone? = nil, sections: [JSONValue]) -> JSONValue {
            var fields: [String: JSONValue] = ["sections": .array(sections)]
            fields["title"] = title.map(JSONValue.string)
            fields["line"] = line?.split(whereSeparator: \.isNewline).first.map { .string(TextClipping.ellipsized(String($0), ViewLine.limit)) }
            fields["tone"] = tone.map { .string($0.rawValue) }
            return .object(fields)
        }

        static func source(_ src: String) -> JSONValue {
            let url = src.hasPrefix("piece:") ? nil : URL(string: src)
            let line = url.map { ($0.host ?? "") + ($0.path.count > 1 ? $0.path : "") }
            return face(title: url?.host ?? "Make piece", line: line, sections: [pixels(src)])
        }

        static func file(_ path: String, _ info: JSONValue) -> JSONValue {
            let fields = info.objectValue ?? [:]
            let changed = fields["modified"]?.stringValue
            var row: [String: JSONValue] = ["title": .string("Changed")]
            row["at"] = changed.map(JSONValue.string)
            let line = changed.flatMap(UserDisplayFormatters.parseISOTimestamp).map { "Changed " + $0.formatted(date: .abbreviated, time: .shortened) }
            let folder = fields["directory"]?.boolValue == true
            return face(title: fields["name"]?.stringValue ?? (path as NSString).lastPathComponent, line: line,
                        sections: (folder ? [] : [pixels(path)]) + [rows([row], id: "of-changed")])
        }

        static func face(of value: JSONValue) -> JSONValue {
            switch value {
            case .int, .double: return face(title: nil, sections: [stat("reads.of.value", label: nil)])
            case .string(let text): return text.isEmpty ? empty : face(title: nil, line: text, sections: [document(text)])
            case .bool, .null: return face(title: nil, line: said(value), sections: [rows([["title": .string(said(value) ?? "Nothing")]])])
            case .array(let items): return list(items, title: nil, tone: nil, above: [])
            case .object(let fields): return record(fields)
            }
        }

        private static var empty: JSONValue { face(title: nil, line: "Nothing here now", sections: [rows([["title": .string("Nothing here now")]])]) }

        private static func record(_ fields: [String: JSONValue]) -> JSONValue {
            let title = fields["title"]?.stringValue.map { TextClipping.ellipsized($0, cell) }
            let stated = states.lazy.compactMap { fields[$0]?.stringValue }.first
            let tone = stated.flatMap(standing(of:))
            let told = fields.filter { !unsaid.contains($0.key) }
            if told.count == 1, let (key, value) = told.first, value.finiteDoubleValue != nil {
                let plain = key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
                return face(title: title, tone: tone, sections: [plain ? stat("reads.of.value." + key, label: words(key))
                    : block("stat", ["label": .string(TextClipping.ellipsized(words(key), cell)), "value": value])])
            }
            let plain = told.filter { !texts.contains($0.key) }.sorted { $0.key < $1.key }.compactMap { key, value in
                said(value).map { row(words(key), $0) }
            }
            if let items = items(in: told) { return list(items, title: title, tone: tone, above: Array(plain.prefix(8))) }
            let text = texts.sorted().lazy.compactMap { told[$0]?.stringValue }.first { !$0.isEmpty }
            let first = plain.first.flatMap { row in row["title"]?.stringValue.map { $0 + " " + (row["value"]?.stringValue ?? "") } }
            guard !plain.isEmpty || text != nil else { return empty }
            return face(title: title, line: stated.map(words) ?? text ?? first, tone: tone,
                        sections: (plain.isEmpty ? [] : [rows(Array(plain.prefix(most)), id: "of-fields")]) + (text.map { [document($0)] } ?? []))
        }

        private static func list(_ items: [JSONValue], title: String?, tone: PartFace.Tone?, above: [[String: JSONValue]]) -> JSONValue {
            guard !items.isEmpty else { return above.isEmpty ? empty : face(title: title, line: "Nothing here now", tone: tone, sections: [rows(above)]) }
            let numbers = items.compactMap(\.finiteDoubleValue)
            if numbers.count == items.count, let last = numbers.last {
                let trace = numbers.suffix(PartFace.Stat.traceLimit).map(JSONValue.double)
                return face(title: title, tone: tone, sections: [block("stat", ["value": .double(last), "trace": .array(trace)])])
            }
            let held = (above.isEmpty ? [] : [rows(above, id: "of-fields")])
            let entries = items.prefix(most).map { $0.objectValue ?? ["value": $0] }
            let line = items.count == 1 ? entries.first.flatMap(name) : "\(items.count) entries"
            if entries.allSatisfy({ time($0) != nil }) {
                let events = entries.map { entry in
                    JSONValue.object(["time": .string(TextClipping.ellipsized(time(entry) ?? "", PartFace.Timeline.timeLimit)), "words": .string(TextClipping.ellipsized(name(entry) ?? "", long))])
                }
                return face(title: title, line: line, tone: tone, sections: held + [block("timeline", ["events": .array(events)])])
            }
            let cells = entries.enumerated().map { index, entry in
                var fields: [String: JSONValue] = ["label": .string(TextClipping.ellipsized(name(entry) ?? String(index + 1), cell))]
                fields["value"] = figures.lazy.compactMap { entry[$0].flatMap(said) }.first { $0 != name(entry) }.map { .string(TextClipping.ellipsized($0, cell)) }
                return JSONValue.object(fields)
            }
            return face(title: title, line: line, tone: tone, sections: held + [block("table", ["rows": .array(cells)])])
        }

        private static func items(in fields: [String: JSONValue], depth: Int = 0) -> [JSONValue]? {
            let found = fields.sorted { $0.key < $1.key }.compactMap { key, value -> [JSONValue]? in
                guard !unsaid.contains(key) else { return nil }
                if let list = value.arrayValue { return list.contains { $0.objectValue != nil } ? list : nil }
                return depth < 2 ? value.objectValue.flatMap { items(in: $0, depth: depth + 1) } : nil
            }
            return found.max { $0.count < $1.count }
        }

        private static func name(_ entry: [String: JSONValue]) -> String? {
            let words = names.lazy.compactMap { entry[$0]?.stringValue }.first { !$0.isEmpty }
                ?? entry.sorted { $0.key < $1.key }.lazy.compactMap { times.contains($0.key) ? nil : said($0.value) }.first
            return words.map { $0.split(whereSeparator: \.isNewline).first.map(String.init) ?? $0 }
        }

        private static func time(_ entry: [String: JSONValue]) -> String? {
            times.lazy.compactMap { entry[$0]?.stringValue }.first { UserDisplayFormatters.parseISOTimestamp($0) != nil }
        }

        private static func standing(of state: String) -> PartFace.Tone? {
            if let tone = PartFace.Tone(rawValue: state) { return tone }
            switch state.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_") {
            case "failed", "failure", "error": return .failed
            case "blocked", "needs_you", "needsyou", "waiting_for_user": return .attention
            case "done", "completed", "complete", "succeeded", "finished", "delivered", "merged": return .done
            case "running", "working", "in_progress", "active": return .live
            default: return nil
            }
        }

        private static func said(_ value: JSONValue) -> String? {
            switch value {
            case .string(let text): text.isEmpty ? nil : TextClipping.ellipsized(text.split(whereSeparator: \.isNewline).joined(separator: " "), long)
            case .int, .double: value.finiteDoubleValue?.formatted(.number.precision(.fractionLength(0...2)))
            case .bool(let on): on ? "Yes" : "No"
            case .array(let items): items.contains { $0.objectValue != nil || $0.arrayValue != nil } || items.isEmpty ? nil
                : TextClipping.ellipsized(items.compactMap(said).joined(separator: ", "), long)
            case .object, .null: nil
            }
        }

        private static func words(_ key: String) -> String {
            var words = ""
            for mark in key {
                if mark == "_" || mark == "-" || mark == "." { words += " " } else if mark.isUppercase, words.last?.isLowercase == true {
                    words += " " + mark.lowercased()
                } else { words.append(mark) }
            }
            return words.prefix(1).uppercased() + words.dropFirst()
        }

        private static func row(_ title: String, _ value: String) -> [String: JSONValue] {
            if UserDisplayFormatters.parseISOTimestamp(value) != nil { return ["title": .string(title), "at": .string(value)] }
            return ["title": .string(title), "value": .string(value)]
        }

        static func rows(_ rows: [[String: JSONValue]], id: String = "of-rows") -> JSONValue {
            .object(["id": .string(id), "style": .string("values"), "rows": .array(rows.enumerated().map { index, row in
                .object(row.merging(["id": .string(id + ":\(index)")]) { $1 })
            })])
        }

        private static func block(_ kind: String, _ fields: [String: JSONValue]) -> JSONValue {
            .object(["id": .string("of-" + kind), "block": .object(["kind": .string(kind), "key": .string("of"), kind: .object(fields)])])
        }

        private static func stat(_ path: String, label: String?) -> JSONValue {
            var fields: [String: JSONValue] = ["bind": .object(["value": .string(path)])]
            fields["label"] = label.map { .string(TextClipping.ellipsized($0, cell)) }
            return block("stat", fields)
        }

        private static func pixels(_ src: String) -> JSONValue {
            let tall = PartFace.Viewport.medium(of: src, remote: src.hasPrefix("http")) == "document"
            return block("view", ["src": .string(src)].merging(tall ? ["aspect": .double(0.8)] : [:]) { $1 })
        }

        private static func document(_ text: String) -> JSONValue {
            var held = String(text.prefix(documentBytes))
            while held.utf8.count > documentBytes { held.removeLast(max(1, (held.utf8.count - documentBytes) / 4)) }
            return .object(["id": .string("of-document"), "block": .object(["kind": .string("document"), "key": .string("of"),
                                                                             "format": .string("markdown"), "text": .string(held)])])
        }

    }
}
