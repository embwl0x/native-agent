import Foundation
import os
import Synchronization
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ActionAnswers.swift` | Action lines combine declarations and successful field names from `chat/answers.json`. Script observations and `answered` put declared keys first only when present in this answer's safe names |

enum ActionAnswers {
    static let limit = 160
    private struct Kept {
        var shapes: [String: JSONValue]
        var writable: Bool
    }
    private static let held = Mutex<[String: Kept]>([:])
    static let receipt: Set<String> = ["call", "effects", "effect", "execution", "read_only", "irreversible", "action", "status",
        "result_class", "dispatch_receipt_id", "dispatch_receipt_source", "argument_form", "understood", "world", "world_evidence", "left_behind"]

    static func line(_ action: AppAction, root: URL = PersistenceCore.defaultDataRoot()) -> String? {
        var shape = declared(action)
        for (key, value) in learned(root).shapes[action.id]?.objectValue ?? [:] where shape[key] == nil || shape[key] == .null {
            shape[key] = value
        }
        return render(shape, first: action.answerKeys)
    }

    static func shape(_ value: JSONValue, for id: String?) -> String? {
        guard var shape = names(value) else { return nil }
        if id == "desk.read", let record = value.objectValue?["record"]?.objectValue {
            var paths: [String] = []
            if record["intention"]?.objectValue?["words"]?.nonblankString != nil { paths.append("record.intention.words") }
            if record["summary"]?.nonblankString != nil { paths.append("record.summary") }
            if value.objectValue?["notes"]?.arrayValue?.first?.objectValue?["text"]?.nonblankString != nil {
                paths.append("notes[].text")
                shape["notes"] = nil
            }
            if !paths.isEmpty {
                if paths.contains(where: { $0.hasPrefix("record.") }) { shape["record"] = nil }
                return render(shape, first: paths)
            }
        }
        let action = id.flatMap { try? AppActions.action($0, in: AppActions.seedActions) }
        let first = action?.answerKeys.filter { shape[$0] != nil } ?? []
        return render(shape, first: first)
    }

    private static func render(_ shape: [String: JSONValue], first: [String]) -> String? {
        let rest = shape.keys.filter { !first.contains($0) }.sorted { (holds(shape[$0]) ? 0 : 1, $0) < (holds(shape[$1]) ? 0 : 1, $1) }
        var line = ""
        for (index, key) in first.enumerated() {
            let part = key + inside(shape[key])
            guard line.isEmpty || line.count + part.count + 3 <= limit else { return line + ", …" }
            line += (index == 0 ? "" : " / ") + part
        }
        for key in rest {
            let part = key + inside(shape[key])
            guard line.isEmpty || line.count + part.count + 2 <= limit else { return line + ", …" }
            line += (line.isEmpty ? "" : ", ") + part
        }
        return line.isEmpty ? nil : line
    }

    static func saw(_ id: String, receipt: JSONValue, root: URL) {
        guard !id.hasPrefix("authored."), case .object(let fields) = receipt, ToolResult(receipt).outcome == .succeeded,
              !["preview", "not_run", "held"].contains(fields["execution"]?.stringValue ?? ""), fields["status"] != .string("preview"),
              fields["result_handle"] == nil, fields["full_result_retained"] != .bool(false),
              fields["ability_run"] == nil, fields["receipts"] == nil, fields["ran"] == nil,
              let seen = names(ToolResult.stepAnswer(receipt)) else { return }
        let key = root.standardizedFileURL.path
        _ = learned(root)
        held.withLock { state in
            guard var kept = state[key], kept.writable else { return }
            var shape = kept.shapes[id]?.objectValue ?? [:]
            for (name, value) in seen {
                if case .array(let rows)? = shape[name], case .array(let more) = value,
                   let known = rows.first?.objectValue, let added = more.first?.objectValue {
                    shape[name] = .array([.object(Dictionary(uniqueKeysWithValues: Set(known.keys).union(added.keys).sorted().prefix(12).map { ($0, JSONValue.null) }))])
                } else if shape[name] == nil || value != .array([]) {
                    shape[name] = value
                }
            }
            if shape.count > 40 { shape = Dictionary(uniqueKeysWithValues: shape.keys.sorted().prefix(40).map { ($0, shape[$0] ?? .null) }) }
            guard kept.shapes[id] != .object(shape) else { return }
            kept.shapes[id] = .object(shape)
            do {
                let file = url(root)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try DurableFiles.atomicWrite(JSONValue.object(kept.shapes).serializedData(pretty: false), to: file, privateFile: true)
                state[key] = kept
            } catch {
                ModuleLog(category: "AppDoor")("What %@ answers could not be kept: %@", id, error.localizedDescription, level: .error)
            }
        }
    }

    private static func url(_ root: URL) -> URL { root.appendingPathComponent("chat/answers.json") }

    private static func learned(_ root: URL) -> Kept {
        let key = root.standardizedFileURL.path
        return held.withLock { state in
            if let known = state[key] { return known }
            var kept = Kept(shapes: [:], writable: true)
            do {
                for (id, saved) in try JSONValue.parse(Data(contentsOf: url(root))).objectValue ?? [:] {
                    if let shape = saved.objectValue.map(checked), !shape.isEmpty { kept.shapes[id] = .object(shape) }
                }
            } catch CocoaError.fileReadNoSuchFile {
            } catch {
                kept.writable = false
                ModuleLog(category: "AppDoor")("What actions answer could not be read: %@", error.localizedDescription, level: .error)
            }
            state[key] = kept
            return kept
        }
    }

    private static func checked(_ saved: [String: JSONValue]) -> [String: JSONValue] {
        var shape: [String: JSONValue] = [:]
        for key in saved.keys.filter(named).sorted().prefix(40) {
            switch saved[key] ?? .null {
            case .object: shape[key] = .object([:])
            case .array(let rows): shape[key] = rows.first?.objectValue.map { JSONValue.array([keys($0)]) } ?? .array([])
            default: shape[key] = .null
            }
        }
        return shape
    }

    private static func names(_ answer: JSONValue) -> [String: JSONValue]? {
        guard case .object(let fields) = answer else { return nil }
        let shape = checked(fields.filter { !receipt.contains($0.key) })
        return shape.isEmpty ? nil : shape
    }

    private static func declared(_ action: AppAction) -> [String: JSONValue] {
        var properties = action.resultSchema.objectValue?["properties"]?.objectValue ?? [:]
        if let nested = properties["result"]?.objectValue?["properties"]?.objectValue {
            properties.removeValue(forKey: "result")
            properties.merge(nested) { own, _ in own }
        }
        let envelope = AppActions.resultEnvelope.objectValue?["properties"]?.objectValue ?? [:]
        var shape: [String: JSONValue] = [:]
        for (key, schema) in properties where envelope[key] == nil && named(key) && !receipt.contains(key) {
            let fields = schema.objectValue ?? [:]
            if let inner = fields["properties"]?.objectValue {
                shape[key] = keys(inner)
            } else if let inner = fields["items"]?.objectValue?["properties"]?.objectValue {
                shape[key] = .array([keys(inner)])
            } else {
                shape[key] = .null
            }
        }
        for key in action.answerKeys where shape[key] == nil { shape[key] = .null }
        return shape
    }

    private static func keys(_ fields: [String: JSONValue]) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: fields.keys.filter(named).sorted().prefix(12).map { ($0, JSONValue.null) }))
    }

    private static func holds(_ value: JSONValue?) -> Bool {
        switch value { case .object?, .array?: true; default: false }
    }

    private static func inside(_ value: JSONValue?) -> String {
        let (fields, open, close): ([String: JSONValue]?, String, String) = switch value {
        case .object(let inner)?: (inner, "{", "}")
        case .array(let items)?: (items.first?.objectValue, "[{", "}]")
        default: (nil, "", "")
        }
        if case .array(let items)? = value, items.isEmpty { return "[]" }
        guard let names = fields?.keys.sorted() else { return "" }
        guard !names.isEmpty else { return open + "…" + close }
        var shown = ""
        for name in names {
            guard shown.count + name.count <= 60 else { return open + shown + ", …" + close }
            shown += (shown.isEmpty ? "" : ", ") + name
        }
        return open + shown + close
    }

    static func named(_ key: String) -> Bool {
        (1...32).contains(key.utf8.count) && key.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }
            && TurnTraceRedactor.redactText(key) == key
    }
}
