import SenseCore
import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `EngineCapabilityLifecycle.swift` | `CapabilityLifecycleCommands`, `ability_manage`, `Parts`, `CapabilityCommandOutcome` |

/// The mounted parts list projects saved state, not the command receipt.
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
        result.refreshTools = input["preview"] != .bool(true) && !["read", "list"].contains(verb)
        return result
    }

    /// Full Mac keeps have decided rows; re-enable only self-disabled parts, and treat dropping as final.
    private func runPart(verb: String, input: [String: JSONValue], steer: [String], turn: Turn,
                         invocation: Parts.Invocation) async -> CapabilityCommandOutcome {
        let fullMac = await AppToolExecutor.freshQuietPosture(dataRoot: dataRoot)?.name == AppToolExecutor.fullMacModeName
        // Agent provenance is never the user’s act; only their own surface can mark it as theirs.
        let parts = Parts(root: dataRoot)
        let id = input["id"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preview = input["preview"] == .bool(true)
        if preview, !["enable", "restore", "drop"].contains(verb) {
            return CapabilityCommandOutcome(false, "Only enable, restore and drop preview here; nothing was done.", [:])
        }
        let outcome: Parts.Outcome
        switch verb {
        case "save":
            let existing = try? parts.row(id)
            if existing == nil, !SwiftToolDispatcher.isAuthorableToolName(Parts.id(id)) {
                return CapabilityCommandOutcome(false, "\(id) is a built-in action's name. Pick another id; nothing was saved.", ["id": .string(id)])
            }
            // Retain pre-save state so the Inbox distinguishes a new keep from a re-enable. The turn program has no row, and its save keeps only an
            // installed program: it was active.
            let before = existing.flatMap { $0["status"] } ?? .string(existing == nil && id == Parts.turnID ? "active" : "draft")
            do {
                let receipt = try await parts.save(input, steer: steer, fullMac: fullMac, invocation: invocation)
                let reply = ToolResult(.object(receipt))
                // This boundary accepts only the owner's exact, case-sensitive status spelling.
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
        case "read", "list":
            do {
                let offset: Int = if case .int(let n)? = input["offset"] { Int(n) } else { 0 }
                let step: Int? = if case .int(let n)? = input["step"] { Int(n) } else { nil }
                let read = verb == "list" ? try parts.list(offset: offset) : try await parts.read(id, offset: offset, step: step)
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
        case "disable": outcome = parts.disable(id, reason: input["reason"]?.scalarText, steer: steer, fullMac: fullMac, ownerAuthorized: false, turn: turn)
        case "drop": outcome = parts.drop(id, pending: input["pending"] == .bool(true), fullMac: fullMac, ownerAuthorized: false, preview: preview, turn: turn)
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
                card = try await SwiftNativeApprovalInbox(root: dataRoot).askUserToInstallScript(
                    skill: name, skillID: fields["id"]?.scalarText ?? id,
                    digest: digest, why: outcome.text,
                    script: try JSONValue.object(shown).serialize(pretty: false), turn: turn)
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
        let decided = await BodyDecidedRow.record(turn: turn,
            requester: kept.fields["state_before"] == .string("draft") ? "keep ability"
                : kept.fields["state_before"] == .string("active") ? "update ability" : "re-enable ability",
            tool: kept.fields["name"]?.scalarText ?? id, sessionID: input["__session_id"]?.scalarText,
            dataRoot: dataRoot, ran: true)
        guard let decided else {
            return CapabilityCommandOutcome(true, kept.detail + " Your decision did not reach the user's Inbox: the Inbox did not write.", kept.fields)
        }
        return CapabilityCommandOutcome(true, kept.detail + " The user sees it in their Inbox"
            + (decided.decisions > 1 ? ", decision \(decided.decisions) on that row." : "."),
            kept.fields.merging(["decided_row": .string(decided.id), "decisions_on_row": .int(Int64(decided.decisions))]) { $1 },
            toolStatus: kept.toolStatus)
    }
}
