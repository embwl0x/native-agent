import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+ReplyRelease.swift` | Letting go of a reply no door can carry, and turn reconciliation |

extension AppToolExecutor {
    @MainActor
    func runReplyLetGo(input: [String: JSONValue]) async -> JSONValue {
        if Task.isCancelled { return ChatToolOutcome.failure(error: CancellationError(), tool: "app", effects: ToolFailureError.Effects.none) }
        let id = (input["id"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = (input["reason"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        guard !id.isEmpty, !reason.isEmpty else {
            return Self.doorRefusal("invalid_args", "Pass the reply's id and reason. Nothing was let go.",
                remedy: "correct_arguments", "Call reply.let_go with id and reason.")
        }
        let store = ExperienceStore.at(root)
        do {
            let released = try await ReplyCompletionLedger.letGoReplies(deliveryIDs: [id], outcome: reason, dataRoot: root)
            if released.contains(id) {
                return try ReplyLetGo(id: id, letGo: reason).answer(status: "ok", ["effects": .string("occurred")])
            }
            try Task.checkCancellation()
            await store.drained()
            try Task.checkCancellation()
            let owed = try await store.experience(id)
            try Task.checkCancellation()
            if let owed, owed.owes["deliver"]?.phase.isSettled == false,
               owed.evidence.contains(where: { $0.source == ReplyCompletionLedger.evidence }) {
                return Self.failure("delivery_unavailable", "The reply's experience still shows delivery owed, "
                    + "but its delivery owner could not confirm an open reply for \(id). Nothing was let go.",
                    extra: ["remedy": .object(["kind": .string("inspect"),
                        "instruction": .string("Read the retained delivery before repairing its record; do not resend the reply."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("agent.jobs")])])])])
            }
            if let owed, id.hasPrefix(Experience.answer(run: "")),
               let key = owed.owes.keys.sorted().first(where: { $0.hasPrefix("deliver:") && owed.owes[$0]?.phase.isSettled == false }),
               let conversation = owed.addressedTo.first(where: { $0.hasPrefix("conversation:") }) {
                let route = String(key.dropFirst("deliver:".count))
                try await TurnRunner.settleReplyCheckpoint(dataRoot: root,
                    sessionId: String(conversation.dropFirst("conversation:".count)),
                    runId: String(id.dropFirst(Experience.answer(run: "").count)), verdict: "let_go", route: route)
                let after = try await store.experience(id)?.owes[key]
                if after?.phase == .accepted {
                    return Self.failure("already_delivered", "\(id)'s answer was delivered to \(route) before it could be let go. Nothing was let go.",
                        extra: ["effects": .string("none")])
                }
                guard let after, after.phase.isSettled else {
                    return Self.failure("still_owed", "\(id)'s delivery to \(route) "
                        + "is still owed: its turn still holds a checkpoint that is unfinished or unreadable. Nothing was let go.",
                        extra: ["effects": .string("none"), "remedy": .object(["kind": .string("inspect"),
                            "instruction": .string("Run doctor.run to read the held checkpoint; do not resend the reply."),
                            "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("doctor.run")])])])])
                }
                guard after.reason == .abandoned else {
                    return Self.failure("already_settled", "\(id)'s delivery to \(route) was already settled as "
                        + "\(after.reason?.rawValue ?? after.phase.rawValue). Nothing was let go.", extra: ["effects": .string("none")])
                }
                try await store.append([.claim(.init(claim: "let go: " + reason, evidence: []))], to: id)
                return try ReplyLetGo(id: id, letGo: reason, delivery: "let_go").answer(status: "ok", ["effects": .string("occurred")])
            }
            if let owed, owed.owes["decide"]?.phase.isSettled == false {
                return Self.failure("person_decides", """
                    \(id) waits on the user's decision; it is theirs to answer, not yours to let go. Nothing was let go.
                    """,
                    extra: ["remedy": .object(["kind": .string("none"),
                        "instruction": .string("Wait on it with desk.wait, or ask the user."), "next_call": .null])])
            }
            return Self.failure("not_owed", "No reply that still waits for a door has id \(id). Nothing was let go.",
                extra: ["remedy": .object(["kind": .string("inspect"), "instruction": .string("Read what is still open for its id."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("record.read"),
                        "args": .object(["of": .string("experiences"), "open_only": .bool(true), "limit": .int(20)])])])])])
        } catch is CancellationError {
            return ChatToolOutcome.failure(error: CancellationError(), tool: "app", effects: .unknown)
        } catch {
            return Self.failure("unreadable", "The reply could not be let go: \(error.localizedDescription) "
                + "Read its current state before trying again.",
                extra: ["effects": .string("unknown"), "remedy": Repair.remedy(owner: "reply delivery lifecycle / experiences/experiences.sqlite",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("doctor.run")])]), tap: nil)])
        }
    }
    @MainActor func runTurnReconcile(input: [String: JSONValue], userAuthorized: Bool) async -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? securityCenter.dataRoot
        do {
            let engine = try interactions.engine.resolve()
            guard engine.dataRoot.standardizedFileURL.path == root.standardizedFileURL.path else {
                throw ToolFailureError("The recovery request belongs to a different data root.", effects: .none)
            }
            try await engine.abandonedTurns.reconcile(
                sessionId: JSONValue.trimmedScalarTextOrEmpty(input["session_id"]),
                turnId: JSONValue.trimmedScalarTextOrEmpty(input["turn_id"]), userAuthorized: userAuthorized)
            return try DetailAnswer(detail: "The saved turn was reconciled.").answer(status: "ok")
        } catch { return ChatToolOutcome.failure(error: error) }
    }
}
