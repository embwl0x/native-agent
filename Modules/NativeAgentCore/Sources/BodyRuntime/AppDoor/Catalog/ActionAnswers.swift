import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `ActionAnswers.swift` | An action's line says its declared answer in at most 160 characters; a script observation names the fields it holds, the declared key first |

enum ActionAnswers {
    static let limit = 160
    static let receipt = ToolResult.doorReceiptFields.union(["call", "effects", "status", "result_class", WhoseWords.key, WhoseWords.sightKey] + ToolResult.worldReceiptFields)

    static func line(_ action: AppAction) -> String? {
        let form = action.answerForm
        guard !form.names.isEmpty else { return nil }
        return form.spelled(limit: limit)
    }

    static func whole(_ action: AppAction) -> String {
        let told = action.answerForm.spelled(limit: 2_000)
        return told.contains("…") ? told + " guide:\(action.id):returns" : told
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
        let shape = kinds(fields)
        return shape.isEmpty ? nil : shape
    }

    private static func kinds(_ answer: [String: JSONValue]) -> [String: JSONValue] {
        checked(answer.filter { !receipt.contains($0.key) })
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
