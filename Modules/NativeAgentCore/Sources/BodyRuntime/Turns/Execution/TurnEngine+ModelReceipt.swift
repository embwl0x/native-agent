import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnEngine+ModelReceipt.swift` | What the agent reads of an `app` receipt: what it came to first and once, in words, with every field that said the same gone (a look or a script that came off is its own answer and says none); a settled call's answer, what changed, the reads it can page again and what a script that threw had read; whatever failed, waits, was cut short or has unknown effects stays whole, and what says whose words these are always stays |

extension TurnEngine {
    nonisolated static func modelReceipt(_ receipt: JSONValue, name: String, input: [String: JSONValue],
                                         priorDispatches: [TurnEngineResult.ToolDispatchRecord] = []) -> JSONValue {
        guard name == "app", case .object(var fields) = receipt else { return receipt }
        if standingWords(receipt) != nil { fields["said"] = .object(["stands": .bool(true)]) }
        if input["script"]?.stringValue != nil { return .object(ModelReceipt.said(ModelReceipt.script(fields), of: fields, script: true)) }
        var looks = WindowLooks(prior: priorDispatches)
        guard let steps = input["actions"]?.arrayValue, case .array(let receipts)? = fields["receipts"] else {
            var shown = ModelReceipt.said(ModelReceipt.call(fields, sent: input), of: fields)
            looks.show(&shown, receipt: fields, sent: input)
            return .object(shown)
        }
        let batch = fields
        fields["receipts"] = .array(receipts.map { child in
            guard case .object(let row) = child else { return child }
            let sent = ReceiptSteps.request(row["step"], in: steps) ?? [:]
            var shown = ModelReceipt.said(ModelReceipt.call(row, sent: sent), of: row)
            looks.show(&shown, receipt: row, sent: sent)
            shown["action"] = row["action"]
            return .object(shown)
        })
        if ModelReceipt.settled(fields) {
            for key in ToolResult.doorReceiptFields { fields[key] = nil }
        }
        return .object(ModelReceipt.said(fields, of: batch, script: true))
    }
}

enum ModelReceipt {
    static func settled(_ fields: [String: JSONValue]) -> Bool {
        let receipt = JSONValue.object(fields), reply = ToolResult(receipt), body = fields["result"]?.objectValue ?? [:]
        guard reply.outcome == .succeeded, !reply.isOpen,
              ["none", "occurred"].contains(reply.effects?.rawValue ?? "none"),
              ["executed", "held"].contains(fields["execution"]?.stringValue ?? "executed"),
              !ChatToolOutcome.isWaitingOnPerson(receipt), !ChatToolOutcome.permissionCardIsUp(receipt),
              !ChatToolOutcome.neverRan(receipt), !ChatToolOutcome.effectsUnknown(receipt) else { return false }
        guard ["remedy", "stopped", "error", "handed_back"].allSatisfy({ (fields[$0] ?? .null) == .null }) else { return false }
        return [fields, body].allSatisfy { !ToolResult.cutShort($0) && !endedBadly($0) }
    }

    static func said(_ shown: [String: JSONValue], of receipt: [String: JSONValue], script: Bool = false) -> [String: JSONValue] {
        guard let came = ActCame(in: receipt) else { return shown }
        var words = came.words
        var fields = unrepeated(shown, came, &words)
        for key in ToolResult.kindReceiptFields { fields[key] = nil }
        if case .object(let body)? = fields["result"] { fields["result"] = .object(unrepeated(body, came, &words)) }
        if (fields["effects"] == .string("none") && came.to != .unknown) || (fields["effects"] == .string("occurred") && came.to == .done)
            || (fields["effects"] == .string("unknown") && came.to == .unknown) { fields["effects"] = nil }
        for key in ["remedy", "try_instead", "next_call", "accepted", "argument_path"] where fields[key] == .null { fields[key] = nil }
        if fields["failure_code"] == receipt["reason"] { fields["failure_code"] = nil }
        let plain = came == ActCame(.done) && (script || ActDid(in: receipt) == .looked) && !fields.isEmpty
        fields[ActCame.key] = plain ? nil : ActCame(came.to, words).json
        return fields
    }

    private static func unrepeated(_ said: [String: JSONValue], _ came: ActCame, _ words: inout String?) -> [String: JSONValue] {
        var fields = said
        for key in ToolResult.bodyReceiptFields + ["result_class", ActCame.key] { fields[key] = nil }
        if ["executed", "not_run"].contains(fields["execution"]?.stringValue) { fields["execution"] = nil }
        if case .object(var detail)? = fields["detail"], detail[ActCame.key]?.stringValue != nil {
            detail[ActCame.key] = nil
            fields["detail"] = .object(detail)
        }
        if let word = fields["outcome"]?.stringValue,
           ChatToolOutcome.ExactResultClass(rawValue: word) != nil || ["done", "not_known"].contains(word) { fields["outcome"] = nil }
        if let word = fields["status"]?.stringValue, ["ok", "success", "succeeded"].contains(word)
            || came.to != .done && ["failed", "failure", "error", "refused", "unknown", "outcome_unknown"].contains(word) { fields["status"] = nil }
        guard let sentence = came.words else { return fields }
        for key in ["detail", "message", "summary", "reason", "error"] {
            guard let text = fields[key]?.stringValue, ChatToolOutcome.explanation(.object([key: .string(text)])) == sentence else { continue }
            if text.count > (words?.count ?? 0) { words = text }
            fields[key] = nil
        }
        if case .object(var error)? = fields["error"], error["message"]?.stringValue == sentence {
            error["message"] = nil
            fields["error"] = error.isEmpty ? nil : .object(error)
        }
        return fields
    }

    private static func endedBadly(_ fields: [String: JSONValue]) -> Bool {
        fields["timed_out"] == .bool(true) || (fields["exit_code"]?.integerValue ?? 0) != 0
    }

    static func call(_ receipt: [String: JSONValue], sent: [String: JSONValue]) -> [String: JSONValue] {
        let shown = MacFourVerbsReply.shown(receipt, action: sent["action"])
        guard settled(receipt) else { return corrected(shown) }
        var fields = shown
        guard let action = sent["action"]?.stringValue, receipt["action"] != nil || action == "files.trash" else {
            for key in ToolResult.answeredReceiptFields where key != "understood" { fields[key] = nil }
            return fields
        }
        lighten(&fields, sent: sent)
        FileActions.present(&fields, action: action)
        if ["files.trash", "make.remove"].contains(action), let id = receipt["undo"]?.objectValue?["args"]?.objectValue?["receipt"] {
            fields["undo"] = nil
            fields["receipt"] = id
            fields["trash_path"] = nil
            fields["changed"] = nil
            if fields["path"] == sent["args"]?.objectValue?["path"] { fields["path"] = nil }
            if fields["status"] == .string("completed"), ActCame(in: receipt)?.to == .done { fields["status"] = nil }
            if action == "make.remove", let body = fields.removeValue(forKey: "result")?.objectValue {
                fields["ref"] = body["ref"]
                fields["versions"] = body["version_count"]
            }
        }
        if receipt["result"] != nil {
            for key in ToolResult.wrappedReceiptFields where key != ToolResult.receiptSideEffects { fields[key] = nil }
            if case .object(var body)? = fields["result"] {
                if body["ability_run"] != nil {
                    let own = body["action"]
                    lighten(&body, sent: sent)
                    body["action"] = own
                }
                run(&body, action: action)
                process(&body, sent: sent)
                fields["result"] = .object(body)
            }
        }
        run(&fields, action: action)
        process(&fields, sent: sent)
        return fields
    }

    private static func corrected(_ receipt: [String: JSONValue]) -> [String: JSONValue] {
        guard let next = receipt["remedy"]?.objectValue?["next_call"], let call = next.objectValue else { return receipt }
        var fields = receipt
        if fields["next_call"] == next { fields["next_call"] = nil }
        if call["tool"] == .string("app"), fields["try_instead"] == call["input"] { fields["try_instead"] = nil }
        return fields
    }

    private static func lighten(_ fields: inout [String: JSONValue], sent: [String: JSONValue]) {
        let was = fields
        for key in ToolResult.doorReceiptFields.union(["guide", "sense_provenance", "side_effects_not_observed"]) { fields[key] = nil }
        fields["understood"] = was["understood"]
        if was["decided_by"] == .string("person") { fields["decided_by"] = was["decided_by"] }
        if was["execution"] == .string("held") { fields["execution"] = was["execution"] }
        if was["effects"] == .string("none") { fields["effects"] = nil }
        for key in ["remedy", "try_instead", "next_call"] where was[key] == .null { fields[key] = nil }
        if was["world"] == .string("observed") { fields["world_evidence"] = nil }
        if [JSONValue.null, .array([])].contains(was["left_behind"] ?? .null) { fields["left_behind"] = nil }
        fields[ToolResult.receiptSideEffects] = seen(was[ToolResult.receiptSideEffects])
    }

    private static func seen(_ effects: JSONValue?) -> JSONValue? {
        guard case .object(var fields)? = effects else { return effects }
        fields["not_observed"] = nil
        if fields["notes_raised"] == .array([]) { fields["notes_raised"] = nil }
        if fields["knocks_delivered"] == .int(0) { fields["knocks_delivered"] = nil }
        return fields.isEmpty ? nil : .object(fields)
    }

    private static func process(_ fields: inout [String: JSONValue], sent: [String: JSONValue]) {
        guard fields["sandbox_mode"] != nil, fields["exit_code"] != nil else { return }
        for key in ToolResult.processReceiptFields { fields[key] = nil }
        if fields["stderr"] == .string("") { fields["stderr"] = nil }
        if fields["cwd"] == sent["args"]?.objectValue?["cwd"] { fields["cwd"] = nil }
    }

    private static func run(_ fields: inout [String: JSONValue], action: String) {
        guard let stamp = fields["ability_run"]?.objectValue, let calls = fields["calls"]?.arrayValue else { return }
        var answer = fields
        for key in ["ability_run", "calls", "changed", "landed", "side_effects_not_observed"] { answer[key] = nil }
        let rows = Rows(calls, changed: fields["changed"], said: [.object(answer)], numbered: false)
        fields = answer
        for key in ["ability", "id", "name"] where action == "authored." + (fields[key]?.stringValue ?? "") { fields[key] = nil }
        if fields["version"] == stamp["version"] { fields["version"] = nil }
        if fields["notebook_changed"] == .bool(false) { fields["notebook_changed"] = nil }
        if fields["runs"] == .int(1) { fields["runs"] = nil }
        fields["changed"] = rows.changed
        fields["calls"] = rows.whole
    }

    static func script(_ receipt: [String: JSONValue]) -> [String: JSONValue] {
        guard case .array(let calls)? = receipt["calls"], let returned = receipt["returned"] else { return receipt }
        let clean = settled(receipt)
        let rows = Rows(calls, changed: receipt["changed"], said: [returned, receipt["log"] ?? .null], numbered: !clean)
        var fields = receipt
        if var sheet = returned.objectValue, (sheet["read_mode"] ?? sheet["result"]?.objectValue?["read_mode"]) == .string("sheet") {
            FileActions.present(&sheet, action: "files.read")
            fields["returned"] = .object(sheet)
        }
        for key in ToolResult.answeredReceiptFields.union(["calls", "landed", "observations", "side_effects_not_observed"]) { fields[key] = nil }
        if clean {
            for key in ToolResult.doorReceiptFields.union(["status", "effects"]) { fields[key] = nil }
            for key in ["remedy", "try_instead"] where fields[key] == .null { fields[key] = nil }
        }
        if fields["notebook_changed"] == .bool(false) { fields["notebook_changed"] = nil }
        fields["changed"] = rows.changed
        fields["calls"] = rows.whole
        let notes = receipt["observations"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let reads = Self.alike(notes.compactMap { rows.read($0) })
        fields["reads"] = reads.isEmpty ? nil : .array(reads.map(JSONValue.object))
        let dropped = notes.flatMap { $0["dropped"]?.arrayValue ?? [] }
        fields["dropped"] = dropped.isEmpty ? nil : .array(dropped)
        return fields
    }

    private static func alike(_ reads: [[String: JSONValue]]) -> [[String: JSONValue]] {
        var lines: [(line: [String: JSONValue], handles: [JSONValue])] = []
        for read in reads {
            var line = read
            let handle = line.removeValue(forKey: "result_handle")
            if let handle, let at = lines.firstIndex(where: { !$0.handles.isEmpty && $0.line == line }) { lines[at].handles.append(handle) }
            else { lines.append((line, handle.map { [$0] } ?? [])) }
        }
        return lines.map { entry in
            var line = entry.line
            let handles = entry.handles.compactMap(\.stringValue)
            if let suffix = line.removeValue(forKey: "checked")?.stringValue {
                let runs = Self.runs(handles)
                let keys = runs.flatMap { $0.count > 2 ? Array($0.prefix(1)) : $0 }
                line["checked"] = .array(keys.map { .string($0 + suffix) })
                let ranges = runs.filter { $0.count > 2 }
                if !ranges.isEmpty {
                    let ends = ranges.map { ($0[0] + suffix, JSONValue.string($0[$0.count - 1] + suffix)) }
                    line["through"] = .object(Dictionary(ends, uniquingKeysWith: { _, latest in latest }))
                }
                return line
            }
            let opened = Self.opened(handles).map(JSONValue.string)
            if !opened.isEmpty { line["in_script"] = opened.count == 1 ? opened[0] : .array(opened) }
            return line
        }
    }

    private static func runs(_ handles: [String]) -> [[String]] {
        func numbered(_ handle: String) -> (prefix: Substring, number: Int)? {
            guard let dash = handle.lastIndex(of: "-"), let number = Int(handle[handle.index(after: dash)...]) else { return nil }
            return (handle[..<dash], number)
        }
        var runs: [[String]] = []
        for handle in handles {
            if let last = runs.last?.last.flatMap(numbered), let next = numbered(handle), last.prefix == next.prefix, last.number + 1 == next.number {
                runs[runs.count - 1].append(handle)
            } else { runs.append([handle]) }
        }
        return runs
    }

    private static func opened(_ handles: [String]) -> [String] {
        runs(handles).flatMap { run -> [String] in
            guard run.count > 2, let first = run.first, let last = run.last else { return run.map { "reads['\($0)']" } }
            return ["reads['\(first)'] to reads['\(last)'], \(run.count) in the order they were read"]
        }
    }

    private struct Rows {
        private(set) var changed: JSONValue?
        private(set) var whole: JSONValue?
        private var names: [Int64: JSONValue] = [:]

        init(_ calls: [JSONValue], changed labels: JSONValue?, said: [JSONValue], numbered: Bool) {
            let changing = ReceiptSteps.labels(labels), said = Said(said)
            var lines: [(line: [String: JSONValue], times: Int64)] = [], whole: [JSONValue] = []
            for call in calls {
                let row = call.objectValue ?? [:], name = row["call"]?.scalarText ?? "", n = row["n"]?.exactIntegerValue
                if let n { names[Int64(n)] = .string(name) }
                let step = ReceiptSteps.Step(name, fields: row, labelled: n.flatMap { changing[$0] } == name)
                guard Self.plain(row), step.issue == nil else { whole.append(.object(ModelReceipt.said(row, of: row))); continue }
                guard step.changed else { continue }
                var line = Self.evidence(row, beyond: said)
                line["call"] = .string(name)
                if numbered { line["n"] = row["n"] }
                if let last = lines.indices.last, lines[last].line == line { lines[last].times += 1 }
                else { lines.append((line, 1)) }
            }
            changed = lines.isEmpty ? nil : .array(lines.map { entry in
                .object(entry.times == 1 ? entry.line : entry.line.merging(["times": .int(entry.times)]) { own, _ in own })
            })
            self.whole = whole.isEmpty ? nil : .array(whole)
        }

        private static func plain(_ row: [String: JSONValue]) -> Bool {
            row["status"] == .string("ok") && ["executed", "held"].contains(row["execution"]?.stringValue ?? "executed")
                && [nil, "none", "occurred"].contains(row["effects"]?.stringValue) && row["would_card"] != .bool(true)
                && ["card_id", "remedy", "reason", "detail", "try_instead"].allSatisfy { (row[$0] ?? .null) == .null }
        }

        private static func evidence(_ row: [String: JSONValue], beyond said: Said) -> [String: JSONValue] {
            let made = (row["ids"]?.objectValue ?? [:])
                .merging((row["artifacts"]?.objectValue?["at"]?.objectValue ?? [:]).filter { $0.key != "cwd" }) { own, _ in own }
            var line = made.filter { !said.holds($0.value, under: $0.key) }
            for key in ["undo", "side_effects", "understood"] where (row[key] ?? .null) != .null { line[key] = row[key] }
            if let id = line["undo"]?.objectValue?["args"]?.objectValue?["receipt"] {
                line["undo"] = nil
                line["receipt"] = id
                line["trash_path"] = nil
            }
            if row["changed"]?.arrayValue?.isEmpty == false { line["changed"] = row["changed"] }
            return line
        }

        func read(_ note: [String: JSONValue]) -> [String: JSONValue]? {
            let withheld = note["not_held"], handle = withheld == nil ? note["result_handle"] : nil
            guard withheld != nil || handle != nil, let n = note["n"]?.integerValue else { return nil }
            var line: [String: JSONValue] = [:]
            line["result_handle"] = handle
            if let name = handle?.stringValue, let key = note["checked"]?.arrayValue?.first?.stringValue, key.hasPrefix(name) {
                line["checked"] = .string(String(key.dropFirst(name.count)))
            }
            line["not_held"] = withheld
            line["call"] = names[n]
            line["value"] = note["value"]
            if note["value"] == nil { line["keys"] = note["shape"] }
            if note["coverage"] != .string("complete") { line["coverage"] = note["coverage"] }
            return line
        }
    }

    private struct Said {
        private var texts: [String] = []
        private var short: Set<[String]> = []

        init(_ values: [JSONValue]) { for value in values { add(value, under: "") } }

        private mutating func add(_ value: JSONValue, under key: String) {
            switch value {
            case .object(let fields): for (key, item) in fields { add(item, under: key) }
            case .array(let items): for item in items { add(item, under: key) }
            case .string(let text) where text.count > 5: texts.append(text)
            default: if let text = value.scalarText { short.insert([key, text]) }
            }
        }

        func holds(_ value: JSONValue, under key: String) -> Bool {
            if case .string(let text) = value, text.count > 5 { return texts.contains { $0.contains(text) } }
            return value.scalarText.map { short.contains([key, $0]) } ?? false
        }
    }
}
