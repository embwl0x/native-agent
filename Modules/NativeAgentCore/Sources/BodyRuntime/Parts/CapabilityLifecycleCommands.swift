import SenseCore
import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import PersistenceCore
// Blueprint: | `CapabilityLifecycleCommands.swift` | `CapabilityLifecycleCommands`, `ability_manage`, `Parts`, `CapabilityCommandOutcome` |

public struct CapabilityCommandOutcome: Sendable {
    public let ok: Bool
    public let detail: String
    public let fields: [String: JSONValue]
    public var refreshTools = false
    public let toolStatus: CapabilityToolStatus?

    init(_ ok: Bool, _ detail: String, _ fields: [String: JSONValue], toolStatus: CapabilityToolStatus? = nil) {
        self.ok = ok
        self.detail = detail
        self.fields = fields
        self.toolStatus = toolStatus
    }
}

public struct CapabilityToolStatus: Sendable {
    public let message: String
    public let succeeded: Bool
}

public struct CapabilityLifecycleCommands: Sendable {
    private let dataRoot: URL
    private static let retry = " Read \(AppToolExecutor.doorDoctor) to see what is wrong, then try again."

    public init(dataRootOverride: URL?) {
        dataRoot = dataRootOverride ?? PersistenceCore.defaultDataRoot()
    }

    public func managePart(verb: String, input: [String: JSONValue], steer: [String], turn: Turn,
                           invocation: Parts.Invocation) async -> CapabilityCommandOutcome {
        var result = await runPart(verb: verb, input: input, steer: steer, turn: turn, invocation: invocation)
        result.refreshTools = input["preview"] != .bool(true) && !["read", "read-version", "list"].contains(verb)
        return result
    }

    func runPart(verb: String, input: [String: JSONValue], steer: [String], turn: Turn,
                         invocation: Parts.Invocation) async -> CapabilityCommandOutcome {
        let fullMac = await AppToolExecutor.freshQuietPosture(dataRoot: dataRoot)?.name == AppToolExecutor.fullMacModeName
        let parts = Parts(root: dataRoot)
        let id = input["id"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preview = input["preview"] == .bool(true)
        if preview, !["enable", "restore", "drop", "save"].contains(verb) {
            return CapabilityCommandOutcome(false, "Only enable, restore, drop and save preview here; nothing was done.", [:])
        }
        let outcome: Parts.Outcome
        switch verb {
        case "save":
            if input["repairs"] != nil {
                return await repair(input, parts: parts, steer: steer, turn: turn, invocation: invocation)
            }
            let existing = try? parts.row(id)
            if existing == nil, !ToolDispatcher.isAuthorableToolName(Parts.id(id)) {
                return CapabilityCommandOutcome(false, "\(id) is a built-in action's name. Pick another id; nothing was saved.", ["id": .string(id)])
            }
            let before = existing.flatMap { $0["status"] } ?? .string(existing == nil && id == Parts.turnID ? "active" : "draft")
            do {
                if preview {
                    try await parts.parseSave(input)
                    return CapabilityCommandOutcome(true, """
                        Arguments and available preflight checks passed, and the code parses. See checks_not_run; this does not prove the \
                        action can run.
                        """, [:])
                }
                let receipt = try await parts.save(input, steer: steer, fullMac: fullMac, invocation: invocation)
                let reply = ToolResult(.object(receipt))
                let exactStatus = receipt["status"]?.stringValue == reply.status
                let detail = receipt["detail"]?.scalarText ?? ""
                guard exactStatus && reply.said("kept") else {
                    return CapabilityCommandOutcome(!(exactStatus && (reply.said("failed") || reply.said("refused"))), detail, receipt)
                }
                return await decided(CapabilityCommandOutcome(true, detail, receipt.merging(["state_before": before]) { $1 }), input: input, id: id, turn: turn)
            } catch PartError.stagedButFailed(let digest, let committed, let why) {
                return CapabilityCommandOutcome(false, committed
                    ? "\(id) is saved as a draft but the call did not complete: \(why). Fix it and ability.save again."
                    : "\(id)'s version write did not complete, so it may or may not be on file: \(why). ability.read it, then ability.save again.",
                    ["effects": .string(committed ? "occurred" : "unknown"), "candidate_digest": .string(digest)])
            } catch let failure as ToolFailureError {
                var fields = failure.failureEvidence(defaultCode: "ability_save_failed")
                fields["remedy"] = Parts.boundedSaveRemedy(fields["remedy"])
                return CapabilityCommandOutcome(false, "\(id.isEmpty ? "The ability" : id) was not saved: \(failure.localizedDescription)",
                    fields)
            } catch {
                let refusal = error as? Parts.SaveRefusal
                if var failure = refusal?.failure ?? (error as? SenseFailure) {
                    failure.remedy = Parts.boundedSaveRemedy(refusal?.failure.remedy)
                    var fields = ChatToolOutcome.failure(error: failure, tool: "ability_manage", effects: ToolFailureError.Effects.none).objectValue ?? [:]
                    if let dependency = refusal?.dependency {
                        fields.merge(dependency.failureEvidence(defaultCode: "ability_save_failed")) { _, original in original }
                        fields["remedy"] = failure.remedy
                    }
                    fields["execution"] = .string("not_run")
                    return CapabilityCommandOutcome(false, fields["detail"]?.stringValue ?? failure.message, fields)
                }
                return CapabilityCommandOutcome(false, "\(id.isEmpty ? "The ability" : id) was not saved: \(error.localizedDescription)", ["effects": .string(
                    "none")])
            }
        case "read", "read-version", "list":
            do {
                let offset: Int = if case .int(let n)? = input["offset"] { Int(n) } else { 0 }
                let step: Int? = if case .int(let n)? = input["step"] { Int(n) } else { nil }
                let read: JSONValue
                if verb == "read-version" {
                    guard let version = input["version"]?.stringValue else {
                        return CapabilityCommandOutcome(false, "Read an exact part with its candidate digest in version.", [:])
                    }
                    read = try parts.readVersion(id, version: version, offset: offset, turn: turn)
                } else if verb == "list" {
                    read = try parts.list(offset: offset, limit: ToolArguments.integerArgument(input["limit"]), reach: turn.reach)
                } else {
                    read = try await parts.read(id, offset: offset, step: step,
                        function: input["function"]?.stringValue, body: input["body"]?.stringValue, reach: turn.reach)
                }
                let reply = ToolResult(read)
                let fields: [String: JSONValue] = if case .object(let fields) = reply.payload { fields } else { [:] }
                let exactStatus = fields["status"]?.stringValue == reply.status
                return CapabilityCommandOutcome(exactStatus && reply.said("ok"), fields["detail"]?.scalarText ?? "", fields)
            } catch { return CapabilityCommandOutcome(false, "Your abilities didn't read (\(error.localizedDescription))." + Self.retry, [:]) }
        case "validate":
            let engine = NativeAgentEngine.forRoot(dataRoot)
            outcome = await parts.validate(id, input: input["input"], capture: input["capture"] == .bool(true),
                faceSampleInput: input["faceSampleInput"], facePages: [engine.pages, engine.phoneMemoryPages], invocation: invocation)
        case "enable", "restore":
            outcome = await parts.enable(id, version: input["version"]?.scalarText,
                                         fullMac: fullMac, ownerAuthorized: false, preview: preview, invocation: invocation)
        case "disable" where input["ids"] != nil && input["ids"] != .null:
            let ids = JSONValue.stringArray(input["ids"]).compactMap(\.trimmedNonEmpty)
            guard id.isEmpty, !ids.isEmpty else {
                return CapabilityCommandOutcome(false, "Pass either id for one ability or ids with the ones to put away; nothing was turned off.",
                    ["reason": .string("invalid_input"), "effects": .string("none")])
            }
            outcome = await parts.disable(all: ids, reason: input["reason"]?.scalarText, steer: steer, fullMac: fullMac, turn: turn)
        case "disable": outcome = await parts.disable(id, reason: input["reason"]?.scalarText, steer: steer, fullMac: fullMac, ownerAuthorized: false, turn: turn)
        case "drop": outcome = await parts.drop(id, pending: input["pending"] == .bool(true), fullMac: fullMac, ownerAuthorized: false, preview: preview, turn: turn)
        default: return CapabilityCommandOutcome(false, "No ability verb is called \(verb).", [:])
        }
        var fields = outcome.fields
        let review = fields.removeValue(forKey: "review")
        if preview || !["enable", "restore"].contains(verb) {
            let status = ["enable", "disable", "restore"].contains(verb)
                ? CapabilityToolStatus(message: outcome.text, succeeded: outcome.ok) : nil
            return CapabilityCommandOutcome(outcome.ok, outcome.text, fields, toolStatus: status)
        }
        if fields["needs_owner"] == .bool(true) {
            let name = fields["name"]?.scalarText ?? id
            let card: ApprovalRecord
            do {
                guard let digest = fields["candidate_digest"]?.scalarText,
                      case .object(let shown)? = review, shown["version"] == .string(digest) else {
                    throw PartError.invalid("The exact version to review is unavailable; read the ability again.")
                }
                card = try await ApprovalInbox(root: dataRoot).askUserToInstallScript(
                    skill: name, skillID: fields["id"]?.scalarText ?? id,
                    digest: digest, why: outcome.text,
                    script: try Self.reviewText(shown), turn: turn)
            } catch {
                return CapabilityCommandOutcome(false, outcome.text + " The card asking the user did not file (\(String(describing: error))): tell them.",
                    fields)
            }
            let next: JSONValue = .object(["tool": .string("app"), "input": .object(["page": .string("inbox")])])
            return CapabilityCommandOutcome(false, outcome.text + " A card asks the user, on the Mac and their phone.",
                    fields.merging(["approval_id": .string(card.id), "approvalId": .string(card.id),
                        "not_run_status": .string("approval_filed"), "next_call": next,
                        "remedy": .object(["kind": .string("wait"), "next_call": next,
                            "instruction": .string("The user has a card for it; it is kept if they approve. Don't retry.")])]) { $1 })
        }
        guard outcome.ok, fields["changed"] != .bool(false) else {
            return CapabilityCommandOutcome(outcome.ok, outcome.text, fields, toolStatus: .init(message: outcome.text, succeeded: outcome.ok))
        }
        return await decided(CapabilityCommandOutcome(true, outcome.text, fields, toolStatus: .init(message: "Ability on", succeeded: true)), input: input,
            id: id, turn: turn)
    }

    private func decided(_ kept: CapabilityCommandOutcome, input: [String: JSONValue], id: String, turn: Turn) async -> CapabilityCommandOutcome {
        if PeerDataTaint.trustedTurn(turn) { return kept }
        let (requester, act): (String, BodyDecidedRow.Act) = switch kept.fields["state_before"] {
        case .string("draft")?: ("keep ability", .kept)
        case .string("active")?: ("update ability", .improved)
        default: ("re-enable ability", .reenabled)
        }
        let decided = await BodyDecidedRow.record(turn: turn, requester: requester,
            tool: kept.fields["name"]?.scalarText ?? id, sessionID: input["__session_id"]?.scalarText,
            dataRoot: dataRoot, act: act)
        guard let decided else {
            return CapabilityCommandOutcome(true, kept.detail + " Your decision did not reach the user's Inbox: the Inbox did not write.", kept.fields)
        }
        return CapabilityCommandOutcome(true, kept.detail + " The user sees it in their Inbox"
            + (decided.decisions > 1 ? ", decision \(decided.decisions) on that row." : "."),
            kept.fields.merging(["decided_row": .string(decided.id), "decisions_on_row": .int(Int64(decided.decisions))]) { $1 },
            toolStatus: kept.toolStatus)
    }

    private static func reviewText(_ shown: [String: JSONValue]) throws -> String {
        var parts = [shown["code"]?.stringValue ?? ""]
        for (key, title) in [("manifest", "What it declares"), ("fixtures", "Its rehearsals"), ("dependencyShapes", "What it calls"),
                             ("prior", "The version it replaces")] {
            guard let value = shown[key], value != .null else { continue }
            parts.append(title + ":\n" + (try plain(value, indent: "  ")).joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    private static func plain(_ value: JSONValue, indent: String) throws -> [String] {
        func leaf(_ value: JSONValue) throws -> String? {
            switch value {
            case .bool(let flag): return flag ? "yes" : "no"
            case .null, .int, .double, .string: return try value.serialize(pretty: false)
            case .array(let items):
                guard !items.isEmpty, items.allSatisfy({ $0.arrayValue == nil && $0.objectValue == nil }) else { return nil }
                return try items.map { try $0.serialize(pretty: false) }.joined(separator: ", ")
            case .object: return nil
            }
        }
        func bare(_ value: JSONValue) -> Bool {
            switch value {
            case .null, .bool(false): true
            case .string(let text): text.isEmpty
            case .array(let items): items.isEmpty
            case .object(let fields): fields.isEmpty
            default: false
            }
        }
        switch value {
        case .object(let fields):
            let keys = fields.keys.sorted()
            var words: [String: String] = [:]
            for key in keys where key.range(of: "^[a-z][A-Za-z0-9]*$", options: .regularExpression) != nil {
                words[key] = key.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
            }
            let spoken = Dictionary(grouping: words.values, by: { $0 }).filter { $0.value.count == 1 }.keys
            var lines: [String] = [], none: [String] = []
            for key in keys {
                guard let field = fields[key] else { continue }
                let name: String
                if let word = words[key], spoken.contains(word) { name = word } else { name = try JSONValue.string(key).serialize(pretty: false) }
                if bare(field) { none.append(name) }
                else if let text = try leaf(field) { lines.append(indent + name + ": " + text) }
                else {
                    lines.append(indent + name + ":")
                    lines += try plain(field, indent: indent + "  ")
                }
            }
            if !none.isEmpty { lines.append(indent + "nothing in: " + none.joined(separator: ", ")) }
            return lines.isEmpty ? [indent + "nothing"] : lines
        case .array(let items):
            if items.isEmpty { return [indent + "nothing"] }
            if let text = try leaf(value) { return [indent + text] }
            return try items.flatMap { item -> [String] in
                if let text = try leaf(item) { return [indent + "- " + text] }
                return [indent + "-"] + (try plain(item, indent: indent + "  "))
            }
        default:
            return [indent + (try leaf(value) ?? "nothing")]
        }
    }
}
