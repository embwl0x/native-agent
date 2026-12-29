import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ReceiptSteps.swift` | `ReceiptSteps` matches each receipt to its numbered request, keeps the proof in a bounded operation row and reads the same outcomes for history and the window |

struct ReceiptSteps {
    typealias Fields = [String: JSONValue]

    static func request(_ number: JSONValue?, in actions: [JSONValue]) -> Fields? {
        guard let n = number?.exactIntegerValue, n > 0, n <= actions.count else { return nil }
        return actions[n - 1].objectValue
    }

    private static func sameStep(_ left: JSONValue, _ right: JSONValue) -> Bool {
        guard let a = left.objectValue, let b = right.objectValue else { return false }
        let first = ToolNameAliases.normalizedBatchStep(a), second = ToolNameAliases.normalizedBatchStep(b)
        guard let name = first["action"]?.nonblankString, second["action"] == .string(name) else { return false }
        if first == second { return true }
        guard name == "mail.send", let to = first["args"]?.objectValue?["to"],
              let other = second["args"]?.objectValue?["to"] else { return false }
        return (to.arrayValue ?? [to]) == (other.arrayValue ?? [other])
    }

    static func labels(_ changed: JSONValue?) -> [Int: String] {
        var names: [Int: String] = [:]
        for label in changed?.arrayValue?.compactMap(\.stringValue) ?? [] {
            let parts = label.split(separator: " ", maxSplits: 3)
            if parts.count == 4, parts[0].first == "#", parts[1] == "line", let n = Int(parts[0].dropFirst()), n > 0 {
                names[n] = String(parts[3])
            }
        }
        return names
    }

    static func undo(_ receipt: String) -> JSONValue {
        .object(["args": .object(["receipt": .string(receipt)])])
    }

    static func forHistory(_ op: JSONValue) -> JSONValue {
        guard case .object(var row) = op else { return op }
        row["undo"] = nil
        return .object(row)
    }

    struct Step {
        let n: Int?
        let call: String
        let args: Fields
        let fields: Fields
        let changed: Bool
        let read: Bool
        let skipped: Bool
        let issue: String?
        let uncertain: Bool

        init(_ call: String, n: Int? = nil, args: Fields = [:], fields: Fields, labelled: Bool = false) {
            self.call = call
            self.n = n
            self.args = args
            self.fields = fields
            let reply = ToolResult(.object(fields))
            let did = ActDid(in: fields), came = ActCame(in: fields)
            let preview = reply.said("preview") || fields["execution"] == .string("preview")
            let skipped = reply.said("skipped") || reply.said("not_run")
            let effect = fields["effects"]?.stringValue.map { ToolFailureError.Effects(reported: $0) }
            let still = fields["changed"] == .bool(false) || reply.said("no_change") || reply.said("unchanged")
            let took = effect == .occurred || effect == .partial
            let done = did == .kept || did == .sent || did == .changed || fields["changed"] == .bool(true) || labelled
            let message = fields["result"]?.objectValue ?? fields
            let hasMessage = message["message_facts"] != nil || message["exchange"] != nil || message["queued_id"] != nil
            let looking = did == .looked || fields["read_only"] == .bool(true)
            let held = !looking && hasMessage && (AgentMessageStanding.savedWord(message) == AgentMessageStanding.pending || fields["execution"] == .string("held"))
            let proved = took || held || !looking && effect == nil && done && !still && fields["execution"] != .string("not_run")
            let disputed = skipped && (proved || effect == .unknown || fields["execution"] == .string("executed")
                || fields["changed"] == .bool(true) || message["accepted"] == .bool(true))
            let changed = !preview && !skipped && proved
            let read = !preview && !skipped && !changed && did == .looked && came?.to == .done && effect != .unknown
            let why = fields["reason"]?.nonblankString ?? reply.failure ?? came?.words ?? fields["detail"]?.nonblankString
            let status: String?
            if disputed { status = "unknown" }
            else if preview || skipped { status = nil }
            else if held { status = "held" }
            else if came?.to == .notDone || reply.outcome.isFailure || effect == .partial {
                let word = reply.said("ok") ? "incomplete" : (reply.status ?? "incomplete")
                status = effect == .unknown ? word + ", effect unknown" : word
            } else if effect == .unknown || came?.to == .unknown || reply.isOpen { status = "unknown" }
            else if changed || read || came?.to == .done && (still || did == .ran || fields[ActCame.key] != nil
                || effect == ToolFailureError.Effects.none && reply.status != nil) { status = nil }
            else { status = "unknown" }
            self.skipped = skipped && !disputed
            self.read = read
            self.changed = changed
            uncertain = status == "unknown" || effect == .unknown
            issue = status.map { word in
                guard let why, why != word else { return word }
                return word + " (" + ChatTranscriptEvidenceRendering.Work.line(why, 160) + ")"
            }
        }

        enum Landing: Equatable {
            case landed(String?), unsure(String?), failed(String?), skipped(Int?)
        }

        var landing: Landing? {
            guard !read, fields["read_only"] != .bool(true) || changed else { return nil }
            let issue = self.issue.map { (n.map { "Step \($0) " } ?? "") + $0 }
            if skipped {
                return .skipped(n)
            } else if changed {
                return .landed(issue)
            } else if let issue {
                let reply = ToolResult(.object(fields))
                if case .waitingOnPermission = reply.recordedActivityVerdict { return nil }
                guard !reply.isWaitingInteraction, reply.outcome != .cancelled else { return nil }
                return uncertain ? .unsure(issue) : .failed(issue)
            } else { return nil }
        }

        var ids: Fields {
            var ids = fields["ids"]?.objectValue ?? [:]
            let places = fields["artifacts"]?.objectValue?["at"]?.objectValue ?? [:]
            ids.merge(places.filter { $0.key != "cwd" }) { own, _ in own }
            let subject = AppActionBinding.declaredBinding(call)?.subject ?? []
            for key in subject + ["handle", "setting", "destination", "path", "id", "message_id", "run_id", "request_id", "exchange"] {
                let value = ChatTranscriptEvidenceRendering.receiptField(key, in: .object(fields)) ?? args[key]
                if ids[key] == nil, let text = value?.scalarText, !text.isEmpty { ids[key] = value }
            }
            if let id = ChatTranscriptEvidenceRendering.receiptField("message_facts", in: .object(fields))?.objectValue?["id"] {
                ids["exchange"] = id
            }
            return ids
        }

        var named: String {
            var seen = Set<String>()
            var targets = ids.sorted { $0.key < $1.key }.compactMap { key, value -> String? in
                guard let text = value.scalarText, seen.insert(text).inserted else { return nil }
                return text
            }
            if let id = ChatTranscriptEvidenceRendering.returnedIdentifier(.object(fields)), seen.insert(id).inserted {
                targets.append(id)
            }
            let text = ([call] + targets).joined(separator: " ")
            return ChatSecretRedactor.redactText(text).replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
        }

        var receipt: String? { fields["undo"]?.objectValue?["args"]?.objectValue?["receipt"]?.stringValue }

        var op: JSONValue {
            var row = fields.filter {
                ["status", "effects", "changed", "version", "result_bytes", "result_digest", "reason", "message_facts",
                 "execution", "read_only", ActDid.key, ActCame.key].contains($0.key)
            }
            row["undo"] = receipt.map(ReceiptSteps.undo)
            row["n"] = n.map { .int(Int64($0)) }
            row["call"] = .string(call)
            if !read && !skipped {
                let targets = ids
                if !targets.isEmpty { row["ids"] = .object(targets) }
            }
            if read {
                row["ids"] = fields["ids"]
                row["read_only"] = nil
                row["execution"] = nil
            }
            if let did = ActDid(in: fields) { row[ActDid.key] = .string(did.rawValue) }
            if let came = ActCame(in: fields), fields[ActCame.key] != nil || read {
                row[ActCame.key] = .string(came.to.rawValue)
            }
            if issue != nil {
                let why = fields["reason"]?.nonblankString ?? ToolResult(.object(fields)).failure
                    ?? ActCame(in: fields)?.words ?? fields["detail"]?.nonblankString
                row["reason"] = why.map { .string(ChatTranscriptEvidenceRendering.Work.line($0, 160)) }
            }
            return ChatSecretRedactor.redactValue(.object(row))
        }
    }

    var rows: [Step] = []
    var omitted = 0

    init?(call: String, input: Fields, result: Fields, saved: Fields = [:]) {
        let script = call == "app script"
        guard script || call == "app actions" else { return nil }
        let actions = input["actions"]?.arrayValue ?? []
        let raw = result[script ? "calls" : "receipts"]?.arrayValue
        let ops = saved["ops"]?.arrayValue
        let compact = raw == nil && ops != nil
        let names = script ? Self.labels(result["changed"] ?? saved["changed"]) : [:]
        if raw == nil, script || actions.isEmpty {
            omitted = max(0, saved["ops_omitted"]?.exactIntegerValue ?? 0)
        }
        var numbered: [Int: Fields] = [:]
        let key = compact || script ? "n" : "step"
        func add(_ value: JSONValue) {
            guard let fields = value.objectValue, let n = fields[key]?.exactIntegerValue, n > 0,
                  script || actions.isEmpty || n <= actions.count else { omitted += 1; return }
            numbered[n] = numbered[n] == nil ? fields : [:]
        }
        for row in raw ?? ops ?? [] { add(row) }
        if !script {
            let skipped = result["not_run"]?.arrayValue ?? []
            if !compact {
                for entry in skipped {
                    guard var fields = entry.objectValue else { omitted += 1; continue }
                    fields["status"] = .string("skipped")
                    add(.object(fields))
                }
            }
            let unrun = result["unrun"]?.arrayValue
            let tailCount = (unrun?.count ?? 0) - skipped.count
            let start = result["next_step"]?.exactIntegerValue
            let all = raw == nil && result["execution"] == .string("not_run")
                && (result["effects"] == nil || result["effects"] == .string("none"))
            for index in actions.indices where numbered[index + 1] == nil {
                let tail = tailCount > 0 && tailCount <= actions.count && index >= actions.count - tailCount
                let after = start.map { $0 > 0 && index + 1 >= $0 } ?? false
                let listed = tail && unrun.map { Self.sameStep($0[$0.count - actions.count + index], actions[index]) } == true
                let skippedHere = listed && (start == nil || after && start == actions.count - tailCount + 1)
                numbered[index + 1] = all || skippedHere ? ["status": .string("skipped")] : [:]
            }
        }
        for n in numbered.keys.sorted() {
            let fields = numbered[n] ?? [:]
            let sent = script ? nil : Self.request(.int(Int64(n)), in: actions)
            let request = sent.map(ToolNameAliases.normalizedBatchStep) ?? [:]
            let name = fields[script || compact ? "call" : "action"]?.nonblankString ?? request["action"]?.nonblankString ?? "call"
            let matches = request["action"]?.nonblankString.map { ToolNameAliases.actionKey($0) == ToolNameAliases.actionKey(name) } ?? true
            var args = request["args"]?.objectValue ?? [:]
            if request["preview"] == .bool(true) { args["preview"] = .bool(true) }
            if !matches, let requested = request["action"]?.nonblankString {
                rows.append(Step(requested, n: n, args: args, fields: [:]))
                continue
            }
            let answer = script && !compact ? CallLedger.published(.object(fields)).objectValue ?? [:] : fields
            rows.append(Step(name, n: n, args: args, fields: answer, labelled: names[n] == name))
        }
        for n in names.keys.sorted() where numbered[n] == nil {
            if let name = names[n] {
                rows.append(Step(name, n: n, fields: [:], labelled: true))
                if omitted > 0 { omitted -= 1 }
            }
        }
    }

    func keep(in evidence: inout Fields) {
        var ops: [(Int, JSONValue)] = [], left = 2_999, missing = omitted
        for step in rows.sorted(by: { !$0.read && $1.read }) {
            let op = step.op
            guard let size = try? op.serialize(pretty: false).count, size + 1 <= left else { missing += 1; continue }
            ops.append((step.n ?? 0, op))
            left -= size + 1
        }
        evidence["ops"] = .array(ops.sorted { $0.0 < $1.0 }.map { $0.1 })
        if missing > 0 { evidence["ops_omitted"] = .int(Int64(missing)) }
    }
}

extension ReceiptAct {
    var operation: JSONValue {
        var row: ReceiptSteps.Fields = ["call": .string(call), "ids": .object(ids.mapValues(JSONValue.string))]
        row["n"] = n.map { .int(Int64($0)) }
        row[ActDid.key] = did.map(JSONValue.string)
        row[ActCame.key] = came.map(JSONValue.string)
        row["execution"] = execution.map(JSONValue.string)
        row["read_only"] = readOnly.map(JSONValue.bool)
        row["status"] = status.map(JSONValue.string)
        row["effects"] = effects.map(JSONValue.string)
        row["changed"] = changed.map(JSONValue.bool)
        row["reason"] = reason.map(JSONValue.string)
        if let facts = messageFacts {
            row["message_facts"] = .object(["id": .string(facts.id), "standing": .string(facts.standing)])
        }
        row["undo"] = receipt.map(ReceiptSteps.undo)
        return .object(row)
    }
}
