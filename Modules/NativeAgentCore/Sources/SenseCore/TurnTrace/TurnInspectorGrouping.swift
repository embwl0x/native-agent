import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `TurnInspectorGrouping.swift` | Mac Inspector usage coverage and bounded redacted rows from persisted evidence |

public enum TurnInspectorGrouping {
    private struct CallMeasurement {
        let title: String
        let errors: [String]
    }

    private struct TurnMeasurements {
        private var measuredTokens: Int64? = 0
        private var hasMeasuredAttempt = false
        private(set) var unmeasuredAttempts: Int?
        private(set) var ttftMs: Int?

        var subtotal: Int? {
            hasMeasuredAttempt ? measuredTokens.flatMap(Int.init(exactly:)) : nil
        }

        mutating func record(_ payload: [String: JSONValue]) -> CallMeasurement {
            var errors: [String] = []
            func checked(_ measurement: @autoclosure () throws -> Int64?) -> Int64? {
                do { return try measurement() }
                catch { errors.append(error.localizedDescription); return nil }
            }
            func count(_ key: String) -> Int? {
                checked(try TraceMeasurement.value(payload[key], field: key)).flatMap(Int.init(exactly:))
            }

            let provider = payload["provider"]?.nonemptyString
            let additive = payload["additiveInputCounters"]?.boolValue
                ?? provider.map { LLMUsageAccounting.additiveInputCounters(for: $0) }
            let input = additive.flatMap { additive in
                LLMUsageAccounting.logicalInputTokens(
                    input: count("inputTokens"),
                    cacheRead: additive ? count("cacheReadInputTokens") : nil,
                    cacheCreation: additive ? count("cacheCreationInputTokens") : nil,
                    additive: additive
                )
            }
            let output = count("outputTokens")
            if ttftMs == nil { ttftMs = count("ttftMs") }

            let gaps = unmeasuredAttempts ?? 0
            if let input, let output,
               let attempt = checked(try TraceMeasurement.add(Int64(input), Int64(output), field: "attempt tokens")) {
                unmeasuredAttempts = gaps
                hasMeasuredAttempt = true
                if let subtotal = measuredTokens {
                    measuredTokens = checked(try TraceMeasurement.add(subtotal, attempt, field: "turn tokens"))
                }
            } else {
                unmeasuredAttempts = gaps + 1
            }
            let inputText = input.map { String($0) } ?? "unavailable"
            let outputText = output.map { String($0) } ?? "unavailable"
            return CallMeasurement(title: "\(inputText) in · \(outputText) out", errors: errors)
        }
    }

    public static func group(_ events: [TurnTraceEvent]) -> [InspectorTurnCard] {
        cards(TurnTraceGrouping.group(events))
    }

    public static func cards(_ groups: [TurnTraceGroup]) -> [InspectorTurnCard] {
        groups.map { group in
            var measurements = TurnMeasurements()
            let rows = Self.rows(group, measuring: &measurements)
            return InspectorTurnCard(
                id: group.id, surface: group.surface, sessionId: group.sessionId,
                rows: rows,
                startedAt: group.startedAt, lastAt: group.lastAt,
                eventCount: group.eventCount, wallMs: group.wallMs,
                llmTokens: measurements.subtotal, ttftMs: measurements.ttftMs,
                unmeasuredAttempts: measurements.unmeasuredAttempts
            )
        }
    }

    private static func rows(_ group: TurnTraceGroup, measuring measurements: inout TurnMeasurements) -> [InspectorEventRow] {
        var begun: Set<String> = []
        var ends: [String: (offset: Int, event: TurnTraceEvent)] = [:]
        for (offset, event) in group.events.enumerated() {
            guard let call = dispatch(event) else { continue }
            if call.phase == "begin" { begun.insert(call.receipt) }
            else if call.phase == "end", begun.contains(call.receipt), ends[call.receipt] == nil { ends[call.receipt] = (offset, event) }
        }
        return group.events.enumerated().compactMap { offset, event -> InspectorEventRow? in
            let call = dispatch(event)
            if let call, call.phase == "end", ends[call.receipt]?.offset == offset { return nil }
            let end = call.flatMap { $0.phase == "begin" ? ends[$0.receipt]?.event : nil }
            let measurement = event.kind == "llm.call" ? measurements.record(event.payload.objectValue ?? [:]) : nil
            return makeRow(event, ended: end, id: "\(group.id)#\(offset)", measurement: measurement)
        }
    }

    private static func dispatch(_ event: TurnTraceEvent) -> (receipt: String, phase: String)? {
        guard event.kind == "tool.dispatch", let payload = event.payload.objectValue, let phase = payload["phase"]?.stringValue,
              let receipt = payload["receipt"]?.objectValue?["id"]?.stringValue else { return nil }
        return (receipt, phase)
    }

    private static func makeRow(_ ev: TurnTraceEvent, ended end: TurnTraceEvent?, id: String,
                               measurement: CallMeasurement?) -> InspectorEventRow {
        let p = ((end ?? ev).payload.objectValue ?? [:])
        let title = measurement?.title ?? rowTitle(kind: ev.kind, payload: p)
        let status = rowStatus(kind: ev.kind, payload: p)
        let duration = p["durationMs"]?.integerValue.flatMap(Int.init(exactly:))
        var details = detailLines(kind: ev.kind, payload: p)
        if let end {
            details.insert(contentsOf: [.init(label: "started", value: ev.ts.formatted(.iso8601)),
                                        .init(label: "ended", value: end.ts.formatted(.iso8601))], at: 0)
        }
        if let errors = measurement?.errors, !errors.isEmpty {
            details.append(.init(label: "Measurement error", value: errors.joined(separator: "\n")))
        }
        let expandable = !details.isEmpty
        let timestampRole: InspectorEventRow.TimestampRole =
            end == nil && (ev.kind == "llm.call" || (ev.kind == "tool.dispatch" && p["phase"] == .string("end"))) ? .end : .start
        return InspectorEventRow(
            id: id,
            kind: ev.kind,
            ts: ev.ts,
            status: status,
            title: title,
            durationMs: duration,
            isExpandable: expandable,
            detailLines: details,
            call: ev.kind == "tool.dispatch" ? p["name"]?.stringValue ?? p["tool"]?.stringValue : nil,
            timestampRole: timestampRole
        )
    }

    private static func rowStatus(kind: String, payload p: [String: JSONValue]) -> InspectorRowStatus {
        if kind == "tool.dispatch", let verdict = p["receipt"]?.objectValue?["resultClass"]?.stringValue {
            return p["phase"] == .string("begin") ? .running
                : ["succeeded": .ok, "failed": .failed, "refused": .failed, "timeout": .failed][verdict] ?? .neutral
        }
        switch p["status"]?.stringValue?.lowercased() {
        case "ok", "success", "succeeded": return .ok
        case "failed", "error", "denied": return .failed
        case "running", "begin", "in_progress": return .running
        default: break
        }
        switch p["phase"]?.stringValue?.lowercased() {
        case "begin", "start": return .running
        case "end", "done": return .ok
        default: return .neutral
        }
    }

    private static func rowTitle(kind: String, payload p: [String: JSONValue]) -> String {
        switch kind {
        case "tool.dispatch":
            return ToolActivityPresentation.progress(p["shown"]?.stringValue ?? p["name"]?.stringValue ?? p["tool"]?.stringValue ?? "tool")
        case "file.touch":
            let tool = p["tool"]?.stringValue ?? "file"
            let mode = p["mode"]?.stringValue.map { " · \($0)" } ?? ""
            let count = p["pathCount"]?.integerValue.flatMap(Int.init(exactly:)).map { " · \($0) path\($0 == 1 ? "" : "s")" } ?? ""
            return tool + mode + count
        case "assembly.stage":
            let recalled = p["recalledCount"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0
            return Self.systemChars(p) + " · \(recalled) recalled"
        case "context.snapshot":
            let cognitive = p["containsCognitiveSubstrate"]?.boolValue == true
                ? " · cognitive"
                : ""
            return Self.systemChars(p) + cognitive
        case "stream.tick":
            if p["thinking"] == .bool(true) { return "thinking" }
            if p["words"] == .bool(true) { return "writing" }
            guard let call = p["call"]?.stringValue, let bytes = p["bytes"]?.integerValue else { return "moving" }
            return "writing \(call) · \(bytes) bytes"
        case "memory.commit":
            return p["id"]?.stringValue.map { "commit \($0)" } ?? "memory.commit"
        case "context.stage":
            return p["stage"]?.stringValue ?? kind
        default:
            return kind
        }
    }

    private static func systemChars(_ p: [String: JSONValue]) -> String {
        p["systemTotalChars"]?.integerValue.flatMap(Int.init(exactly:)).map { "system \($0) chars" } ?? "system chars unrecorded"
    }

    private static func detailLines(kind: String, payload p: [String: JSONValue]) -> [InspectorEventRow.DetailLine] {
        var out: [InspectorEventRow.DetailLine] = []
        func add(_ label: String, _ key: String) {
            if let v = displayValue(p[key]) {
                out.append(.init(label: label, value: v))
            }
        }
        func addChunked(_ label: String, _ key: String) {
            guard let value = chunkedString(p[key]), !value.isEmpty else { return }
            out.append(.init(label: label, value: value))
        }
        switch kind {
        case "tool.dispatch":
            add("name", "name")
            add("ran", "ran")
            if p["phase"] == .string("end"), p["receipt"]?.objectValue?["resultClass"] == .string("cancelled") {
                out.append(.init(label: "status", value: "cancelled"))
            } else {
                add("status", "status")
            }
            add("args", "args")
            add("result", "result")
            add("error", "error")
        case "file.touch":
            add("tool", "tool")
            add("mode", "mode")
            if case .array(let arr)? = p["paths"] {
                for (i, v) in arr.enumerated() {
                    if case .string(let s) = v {
                        out.append(.init(label: "path[\(i)]", value: s))
                    }
                }
            }
        case "assembly.stage":
            add("stableChars", "stableChars")
            add("dynamicChars", "dynamicChars")
            add("historyChars", "historyChars")
            add("currentChars", "currentChars")
            add("systemTotalChars", "systemTotalChars")
            add("recalledCount", "recalledCount")
        case "context.snapshot":
            add("model", "model")
            add("runId", "runId")
            add("systemChars", "systemTotalChars")
            add("stableChars", "stableChars")
            add("dynamicChars", "dynamicChars")
            add("userChars", "userMessageChars")
            add("toolSchemas", "toolSchemaCount")
            add("recalled", "recalledCount")
            addChunked("stable", "stablePreview")
            addChunked("dynamic", "dynamicPreview")
            addChunked("system", "systemPreview")
            addChunked("cognitive", "cognitivePreview")
            addChunked("user", "userPreview")
            if let tools = p["toolNames"]?.arrayValue?.compactMap(\.stringValue), !tools.isEmpty {
                out.append(.init(label: "tools", value: tools.joined(separator: ", ")))
            }
            if let recalled = recalledDisplay(p["recalled"]), !recalled.isEmpty {
                out.append(.init(label: "memories", value: recalled))
            }
        case "context.stage":
            add("stage", "stage")
            add("elapsedMs", "elapsedMs")
            add("counts", "counts")
            add("labels", "labels")
        case "llm.call":
            add("provider", "provider")
            add("model", "model")
            add("purpose", "purpose")
            if let charge = p["openRouterCredits"]?.objectValue {
                if let cost = charge["cost"]?.stringValue { out.append(.init(label: "OpenRouter credits", value: cost)) }
                if let own = charge["is_byok"]?.boolValue { out.append(.init(label: "Your own key", value: own ? "Yes" : "No")) }
            }
            add("inputTokens", "inputTokens")
            add("outputTokens", "outputTokens")
            add("cacheRead", "cacheReadInputTokens")
            add("cacheCreation", "cacheCreationInputTokens")
            add("cacheWrite", "cacheWriteInputTokens")
            add("cacheWrite30m", "cacheWrite30mInputTokens")
            add("cacheWrite12h", "cacheWrite12hInputTokens")
            add("cacheWrite5m", "cacheWrite5mInputTokens")
            add("cacheWrite1h", "cacheWrite1hInputTokens")
            add("ttftMs", "ttftMs")
        default:
            break
        }
        return out
    }

    private static func chunkedString(_ v: JSONValue?) -> String? {
        guard let chunks = v?.arrayValue?.compactMap(\.stringValue) else { return nil }
        return chunks.joined()
    }

    private static func recalledDisplay(_ v: JSONValue?) -> String? {
        guard case .array(let rows)? = v else { return nil }
        let rendered = rows.enumerated().compactMap { index, value -> String? in
            guard case .object(let obj) = value else { return nil }
            let id = obj["id"]?.stringValue.map { "\($0): " } ?? "#\(index + 1): "
            let preview = chunkedString(obj["preview"]) ?? displayValue(obj["preview"]) ?? ""
            guard !preview.isEmpty else { return nil }
            return id + preview
        }
        return rendered.isEmpty ? nil : rendered.joined(separator: "\n\n")
    }

    private static func displayValue(_ v: JSONValue?) -> String? {
        if let text = v?.scalarText { return text }
        switch v {
        case .array, .object:
            return (try? v?.serialize(pretty: false)) ?? nil
        default:
            return nil
        }
    }
}
