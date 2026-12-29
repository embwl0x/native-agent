import Foundation
import DeskCore
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `ChatToolDispatchTracer+ActAccount.swift` | The account of an act at completion: what it did and came to, what it was about, what it answered and its steps in order |

extension ChatToolDispatchTracer {
    final class ActSteps: NativeAgentCore.TurnPart, Sendable {
        static let unset: ActSteps? = nil
        let turnID: String
        let id: String
        let script: Bool
        let ask = Mutex<SessionStory.Ask?>(nil)
        let command = Mutex<ActThings.Launch?>(nil)
        let accounts = Mutex<[(account: JSONValue, digest: JSONValue?)]>([])

        init(turnID: String, id: String, script: Bool) {
            self.turnID = turnID
            self.id = id
            self.script = script
        }

        func include(_ account: JSONValue, result: JSONValue, act: ActSaid, receiptID: String) {
            var digest: JSONValue?
            if script, var fields = result.objectValue {
                fields["dispatch_receipt_id"] = .string(receiptID)
                fields["dispatch_receipt_source"] = .string("detail")
                act.write(on: &fields)
                digest = (try? CallLedger.measured(.object(fields)))?["result_digest"]
            }
            accounts.withLock { $0.append((account, digest)) }
        }
    }

    static func actAccount(tool: String, input: [String: JSONValue], turn: Turn,
                           evidence: [String: JSONValue], retained: JSONValue?, act: ActSaid, steps: ActSteps?,
                           started: Date, dataRoot: URL) -> JSONValue? {
        guard let retained, let id = evidence["id"], let action = evidence["action"] else { return nil }
        let masked = MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn)
        let arguments = tool == "app" ? masked["args"]?.objectValue ?? masked : masked
        let target = arguments.filter { key, _ in
            !key.hasPrefix("__") && !["reason", "preview", "body", "content", "data", "attachments"].contains(key)
                && !(tool == "app" && masked["args"] == nil && ["action", "step", "say", "script", "actions"].contains(key))
        }
        var account: [String: JSONValue] = ["id": id, "action": action]
        act.write(on: &account)
        let children = steps?.accounts.withLock { $0 } ?? []
        let program = tool == "app" && (input["script"] != nil || input["actions"] != nil)
        var outcome = actOutcome(retained, program: program)
        let aimed = act.did != .looked ? target : target.filter { _, value in
            switch value {
            case .string(let text): text.utf8.count <= 512
            case .bool, .int, .double: true
            case .null, .array, .object: false
            }
        }
        if !aimed.isEmpty {
            guard let text = try? TurnTraceRedactor.redactValue(.object(aimed)).serialize(pretty: false),
                  let safe = try? JSONValue.parse(Data(ChatSecretRedactor.redactText(text).utf8)) else { return nil }
            account["target"] = safe
        }
        if outcome["dispatch_receipt_id"] == id { outcome["dispatch_receipt_id"] = nil }
        if program, let fields = retained.objectValue {
            let observed = Set(children.compactMap { $0.digest })
            let ids = Set(children.compactMap { $0.account.objectValue?["id"] })
            for key in ["calls", "receipts"] {
                guard let rows = fields[key]?.arrayValue else { continue }
                let unmatched = rows.compactMap { row -> JSONValue? in
                    let step = row.objectValue ?? [:]
                    if let id = step["dispatch_receipt_id"], ids.contains(id) { return nil }
                    if let digest = step["result_digest"], observed.contains(digest) { return nil }
                    var facts = key == "receipts" ? actOutcome(row, program: false)
                        : (receiptFields(row, forAccount: true).objectValue ?? [:])
                    for name in ["call", "action", "n", "step"] { facts[name] = step[name] }
                    return .object(facts)
                }
                if !unmatched.isEmpty { outcome[key] = .array(unmatched) }
            }
        }
        if !program {
            let opened = tool == "app" && masked["action"] == nil && masked["item"] != nil
                ? AppActionBinding.link(page: masked["page"]?.stringValue, item: masked["item"]?.stringValue) : nil
            let command = steps?.command.withLock { $0 }
            if let folders = command?.paths.folders, !folders.isEmpty {
                account["folders"] = .array(folders.sorted().map(JSONValue.string))
            }
            let body = retained.objectValue?["result"]?.objectValue ?? retained.objectValue
            let picture = (action == .string("files.read") || tool == "read_file") && ["sheet", "sheet_original"].contains(body?["read_mode"]?.stringValue ?? "")
            let sheet = picture ? body?["name"]?.stringValue.map { FileSystemActions.Original.prefix + $0 } : nil
            account["pictureSheet"] = sheet.map(JSONValue.string)
            let things = ActThings.named(action: action.stringValue ?? tool, arguments: target, opened: opened, result: retained,
                sheet: sheet.map { turn.execution?.drawn($0) ?? [] }, readOnly: act.did == nil || act.did == .looked,
                started: started, dataRoot: dataRoot, command: command)
            if let steps, steps.turnID == turn.id, id == .string(steps.id), let ask = steps.ask.withLock({ $0 }),
               things.contains(where: { $0.session == ask.session }) {
                account["ask"] = ask.json
                if let looks = turn[SessionStory.Looks.self], looks.turnID == turn.id {
                    looks.remember(ask, following: turn[SessionStory.Ask.self])
                }
            }
            if !things.isEmpty { account[MemoryManagerAct.aboutKey] = .array(things.map(\.json)) }
        }
        account["outcome"] = .object(outcome)
        guard var safe = MemoryManagerAct.redactDigestEvidence(.object(account)).objectValue else { return nil }
        if !children.isEmpty {
            let outer = safe["outcome"]?.objectValue
            safe["steps"] = .array(children.map { child in
                guard !program, var row = child.account.objectValue, row["action"] == safe["action"],
                      var facts = row["outcome"]?.objectValue else { return child.account }
                if row["target"] == safe["target"] { row["target"] = nil }
                row["action"] = nil
                if outer?["read_only"] == .bool(true), outer?["coverage"] != nil,
                   facts["read_only"] == nil, (facts["effects"] ?? .string("none")) == .string("none") {
                    facts = facts.filter { $0.key == "status" }
                }
                facts = facts.filter { outer?[$0.key] != $0.value }
                row["outcome"] = facts.isEmpty ? nil : .object(facts)
                return .object(row)
            })
        }
        return .object(safe)
    }

    private static func actOutcome(_ value: JSONValue, program: Bool) -> [String: JSONValue] {
        guard let fields = value.objectValue else { return ["returned": value] }
        let result = fields["result"]?.objectValue
        let status = fields["status"] ?? result?["status"] ?? .string("ok")
        let marks = [fields, result].compactMap { $0 }
        if !program, (fields["read_only"] ?? result?["read_only"]) == .bool(true),
           marks.allSatisfy({ ($0["effects"] ?? .string("none")) == .string("none") }) {
            let partial = marks.contains {
                AppToolExecutor.doorReadsOn($0) == true
                    || !ChatToolOutcome.hasReadEvidence(.object($0), completeOnly: true, verdict: .succeeded)
            }
            let declared = fields["coverage"] ?? result?["coverage"]
            let coverage = partial || declared == .bool(false) ? "partial" : declared?.stringValue ?? "complete"
            var read: [String: JSONValue] = ["status": status, "read_only": .bool(true), "coverage": .string(coverage)]
            read["scope"] = declared?.objectValue?["scope"]
            return read
        }
        var outcome = receiptFields(value, forAccount: true).objectValue ?? [:]
        outcome["status"] = status
        if fields["action"] != nil, let returned = fields["result"], returned.objectValue == nil {
            outcome["result"] = returned
        } else if fields["action"] != nil, let owner = outcome["result"]?.objectValue {
            var distinct: [String: JSONValue] = [:]
            for (key, fact) in owner {
                if let outer = outcome[key], outer != fact { distinct[key] = fact }
                else { outcome[key] = fact }
            }
            outcome["result"] = distinct.isEmpty ? nil : .object(distinct)
        }
        return outcome
    }
}
