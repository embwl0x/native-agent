import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+RepairRelease.swift` | Explicit release of owed repairs and turn reconciliation |

extension AppToolExecutor {
    @MainActor
    func runRepairLetGo(input: [String: JSONValue]) async -> JSONValue {
        if Task.isCancelled { return ChatToolOutcome.failure(error: CancellationError(), tool: "app", effects: ToolFailureError.Effects.none) }
        var id = (input["id"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = (input["reason"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (input["operation_prefix"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        if !prefix.isEmpty { return await letGoRepairs(operationPrefix: prefix, reason: reason, alsoNamed: id, root: root) }
        guard !id.isEmpty, !reason.isEmpty else {
            return Self.doorRefusal("invalid_args", "Pass id (from an OWED line on your home) and reason. Nothing was let go.",
                remedy: "correct_arguments", "Call repair.let_go with id and reason.")
        }
        let store = ExperienceStore.at(root)
        do {
            let released = try await ReplyCompletionLedger.letGoReplies(deliveryIDs: [id], outcome: reason, dataRoot: root,
                configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: root))
            if released.contains(id) {
                return .object(["status": .string("ok"), "id": .string(id), "let_go": .string(reason), "effects": .string("occurred")])
            }
            try Task.checkCancellation()
            await store.drained()
            try Task.checkCancellation()
            var owed = try await store.experience(id)
            try Task.checkCancellation()
            if owed == nil {
                let short = id.count >= 6 && !id.contains(":")
                let named = try await store.open().filter { debt in
                    RepairOwed.isOwed(debt) && (RepairDebt(debt).operation.map { $0 == id || $0.hasSuffix(":" + id) } == true
                        || short && debt.id.split(separator: ":").contains { $0.hasPrefix(id) })
                }
                if named.count == 1 { owed = named[0]; id = named[0].id }
                else if named.count > 1 {
                    return Self.failure("ambiguous_id", "\(id) names \(named.count) open repairs; pass the full id of the one to let go. Nothing was let go.",
                        extra: ["choices": .array(named.prefix(8).map { .string($0.id) })])
                }
            }
            try Task.checkCancellation()
            if let owed, owed.owes["deliver"]?.phase.isSettled == false,
               owed.evidence.contains(where: { $0.source == "codex-completion-lifecycle" }) {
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
                return .object(["status": .string("ok"), "id": .string(id), "let_go": .string(reason),
                    "delivery": .string("let_go"), "effects": .string("occurred")])
            }
            if let owed, owed.owes["decide"]?.phase.isSettled == false {
                return Self.failure("person_decides", """
                    \(id) waits on the user's decision; it is theirs to answer, not yours to let go. Nothing was let go.
                    """,
                    extra: ["remedy": .object(["kind": .string("none"),
                        "instruction": .string("Wait on it with desk.wait, or ask the user."), "next_call": .null])])
            }
            guard let owed, owed.owes["repair"]?.phase.isSettled == false else {
                return Self.failure("not_owed", "Nothing open that you owe has id \(id). Nothing was let go.",
                    extra: ["remedy": .object(["kind": .string("inspect"),
                        "instruction": .string("Read the OWED lines on your home for the ids still owed."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("home")])])])])
            }
            try await store.append([.claim(.init(claim: "let go: " + reason, evidence: [])),
                                    .letGo(key: "repair", reason: .abandoned)], to: id)
            return .object(["status": .string("ok"), "id": .string(id), "let_go": .string(reason), "effects": .string("occurred")])
        } catch is CancellationError {
            return ChatToolOutcome.failure(error: CancellationError(), tool: "app", effects: .unknown)
        } catch {
            return Self.failure("unreadable", "Reply or repair settlement could not complete: \(error.localizedDescription) "
                + "Read its current state before trying again.",
                extra: ["effects": .string("unknown"), "remedy": Repair.remedy(owner: "reply delivery lifecycle / experiences/experiences.sqlite",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("doctor.run")])]), tap: nil)])
        }
    }
    private func letGoRepairs(operationPrefix prefix: String, reason: String, alsoNamed id: String, root: URL) async -> JSONValue {
        guard id.isEmpty, !reason.isEmpty else {
            return Self.doorRefusal("invalid_args", "Pass operation_prefix or id, not both, and a reason. Nothing was let go.",
                remedy: "correct_arguments", "Call repair.let_go with operation_prefix and reason.")
        }
        let store = ExperienceStore.at(root)
        let ids: [String]
        do {
            await store.drained()
            try Task.checkCancellation()
            ids = try await store.open().filter { debt in
                RepairOwed.isOwed(debt) && RepairDebt(debt).operation?.hasPrefix(prefix) == true
            }.map(\.id)
            try Task.checkCancellation()
        } catch is CancellationError {
            return ChatToolOutcome.failure(error: CancellationError(), tool: "app", effects: ToolFailureError.Effects.none)
        } catch {
            return Self.failure("unreadable", "Open repairs could not be read: \(error.localizedDescription) Nothing was let go.",
                extra: ["effects": .string("none"), "remedy": Repair.remedy(owner: "experiences/experiences.sqlite",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("doctor.run")])]), tap: nil)])
        }
        guard !ids.isEmpty else {
            return Self.doorRefusal("not_owed", "No open repair's operation starts with \(prefix). Nothing was let go.",
                remedy: "inspect", "Read the OWED lines on your home for the operations still owed.", next: ["page": .string("home")])
        }
        var released = 0
        var refused: [JSONValue] = []
        var unverifiedEffects = false
        for each in ids {
            if Task.isCancelled { break }
            let result = await runRepairLetGo(input: ["id": .string(each), "reason": .string(reason)])
            if case .object(let fields) = result, fields["effects"] == .string("unknown") { unverifiedEffects = true }
            if case .object(let fields) = result, fields["status"] == .string("ok") { released += 1 } else {
                refused.append(.object(["id": .string(each), "result": result]))
            }
        }
        return .object(["status": .string(Task.isCancelled ? "cancelled" : refused.isEmpty ? "ok" : "partial"),
            "operation_prefix": .string(prefix), "unattempted": .int(Int64(ids.count - released - refused.count)),
            "let_go": .string(reason), "released": .int(Int64(released)), "refused_count": .int(Int64(refused.count)),
            "refused": .array(Array(refused.prefix(10))), "effects": .string(unverifiedEffects ? "unknown" : released > 0 ? "occurred" : "none")])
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
            return .object(["status": .string("ok"), "detail": .string("The saved turn was reconciled.")])
        } catch { return ChatToolOutcome.failure(error: error) }
    }
}
