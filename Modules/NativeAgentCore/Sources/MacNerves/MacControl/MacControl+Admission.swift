import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import CoreGraphics
// Blueprint: | `MacControl+Admission.swift` | Canonical desktop policy and input admission; passive observation carries no motor authority |

extension MacControl {

    enum GatePreflightOutcome {
        case refuse(MacControlResult)
        case proceed(fullMacAdmitted: Bool)
    }

    func gatePreflightOutcome(
        action: String,
        body: [String: JSONValue],
        turn: Turn, context: MacOperationContext
    ) async throws -> GatePreflightOutcome {
        let checkedPolicy: MacControlPolicy?
        do { checkedPolicy = try await policyProvider?.currentPolicy(turn: turn) }
        catch {
            return .refuse(Self.refusalResult(
                action: action,
                reason: "mac_control_policy_unavailable: \(error.localizedDescription)",
                remedy: Repair.why(owner: "trust/policy.json", tap: "Trust",
                    instruction: "Preserve the saved policy bytes and repair the authority before continuing.")
            ))
        }
        let fullMacAdmitted = checkedPolicy?.fullMacAdmitted == true || turn.fullMacAdmitted
        if let refusal = try await turn.holding(\.fullMacAdmitted, fullMacAdmitted, { turn in
            try await MacAppActGate.requestRefusal(tool: action, input: body, dataRoot: permissionDataRoot, turn: turn, context: context)
        }) { return .refuse(refusal.result(action: action).recording(["effects": .string("none")])) }
        guard let provider = policyProvider, let policy = checkedPolicy,
              let category = macControlGateCategory(forAction: action) else {
            return .proceed(fullMacAdmitted: fullMacAdmitted)
        }
        let trigger = body["trigger"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "user"

        let decision = MacControlGate.gate(policy, category: category, trigger: trigger)
        if !decision.allowed {
            let result = Self.refusalResult(action: action, reason: decision.reason, remedy: decision.remedy)
            await emitBlockedAudit(action: action, category: category, reason: decision.reason, trigger: trigger, policy: policy, turn: turn)
            return .refuse(result)
        }
        if TrustCenterMacControlPolicyProvider.requiresFullMac(for: action),
           !(policy.trustPolicy.map { PermissionLaw.posture($0) == .fullMac } ?? false) {
            let reason = TrustCenterMacControlPolicyProvider.fullMacInactive(for: action)
            let result = Self.refusalResult(action: action, reason: reason)
            await emitBlockedAudit(action: action, category: category, reason: reason, trigger: trigger, policy: policy, turn: turn)
            return .refuse(result)
        }
        let pathKeys = macControlFilePolicyPathKeys(forAction: action)
        if let answer = await provider.authorize(tool: action, input: body, turn: turn), answer.level != .auto {
            let reason = (answer.level == .confirm ? "needs_approval: " : "blocked: ") + answer.reason
            let result = Self.refusalResult(action: action, reason: reason, remedy: answer.remedy)
            await emitBlockedAudit(action: action, category: category, reason: reason, trigger: trigger, policy: policy, turn: turn)
            return .refuse(result)
        }
        if !pathKeys.isEmpty {
            let paths: [String] = pathKeys.compactMap { key in
                guard let v = body[key]?.stringValue, !v.isEmpty else { return nil }
                return v
            }
            let anySensitive = paths.contains { MacControlSensitivePathFence.reason(forPath: $0) != nil }
            if !anySensitive, !paths.isEmpty,
               let reason = MacControlGate.fileReason(policy, forPaths: paths) {
                let result = Self.refusalResult(action: action, reason: reason)
                await emitBlockedAudit(action: action, category: category, reason: reason, trigger: trigger, policy: policy, turn: turn)
                return .refuse(result)
            }
        }
        return .proceed(fullMacAdmitted: fullMacAdmitted)
    }

    private static func refusalResult(
        action: String,
        reason: String,
        remedy: JSONValue? = nil
    ) -> MacControlResult {
        MacControlResult(
            ok: false,
            action: action,
            output: .object([
                "ok": .bool(false),
                "status": .string("blocked"),
                "error": .string(reason),
                "block_reason": .string(reason),
                "blocked_by": .string("swift_gate_preflight"),
                "effects": .string("none"),
                "remedy": remedy ?? .null,
            ]),
            error: reason,
            durationMs: 0,
            httpStatus: 403
        )
    }


    static func axLimits(from body: [String: JSONValue]) -> MacAXLimits {
        return MacAXLimits(
            maxNodes: body["max_nodes"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacAXLimits.hardMaxNodes,
            maxDepth: body["max_depth"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacAXLimits.hardMaxDepth
        )
    }

    func axUntrustedResult(action: String) -> MacControlResult {
        let error = "accessibility_not_trusted"
        return MacControlResult(
            ok: false,
            action: action,
            output: .object([
                "trusted": .bool(false),
                "status": .string("not_trusted"),
                "error": .string(error),
                "note": .string(MacAccessibilityReader.notTrustedNote),
                "remedy": MacFourVerbsReply.privacyRemedy(error) ?? .null,
            ]),
            error: error,
            durationMs: 0
        )
    }

    func injectionRefusal(
        action: String,
        error: String,
        status: Int? = nil,
        extra: [String: JSONValue] = [:]
    ) -> MacControlResult {
        var output: [String: JSONValue] = [
            "ok": .bool(false),
            "status": .string("failed"),
            "error": .string(error),
        ]
        for (key, value) in extra { output[key] = value }
        return MacControlResult(
            ok: false,
            action: action,
            output: .object(output),
            error: error,
            durationMs: 0,
            httpStatus: status
        )
    }

    func injectionPreconditions(action: String, requiresSink: Bool, context: MacOperationContext) -> MacControlResult? {
        guard accessibilityActSource(context: context).isTrusted() else {
            return injectionRefusal(
                action: action,
                error: "accessibility_not_trusted",
                extra: ["note": .string(MacAccessibilityReader.notTrustedNote)]
            )
        }
        if requiresSink, !eventSink.isAvailable {
            return injectionRefusal(action: action, error: "event_injection_unavailable")
        }
        return nil
    }

    func injectionApprovalRefusal(
        action: String,
        reason: String,
        body: [String: JSONValue],
        turn: Turn
    ) async -> MacControlResult {
        let result = Self.refusalResult(action: action, reason: reason)
        if let provider = policyProvider {
            let policy: MacControlPolicy
            do { policy = try await provider.currentPolicy(turn: turn) }
            catch {
                return Self.refusalResult(action: action,
                    reason: "mac_control_policy_unavailable: \(error.localizedDescription)",
                    remedy: Repair.why(owner: "trust/policy.json", tap: "Trust",
                        instruction: "Preserve the saved policy bytes and repair the authority before continuing."))
            }
            await emitBlockedAudit(
                action: action,
                category: macControlGateCategory(forAction: action) ?? "accessibility",
                reason: reason,
                trigger: body["trigger"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "user",
                policy: policy,
                turn: turn
            )
        }
        return result
    }

    static func handDurationMilliseconds(_ value: JSONValue?, field: String, defaultMilliseconds: Int,
                                         range: ClosedRange<Double>) throws -> Int {
        guard let value else { return defaultMilliseconds }
        guard let seconds = value.numberValue(coercingStrings: false, finiteOnly: true), range.contains(seconds) else {
            throw NSError(domain: "MacControlArguments", code: 400,
                userInfo: [
                    NSLocalizedDescriptionKey: "invalid_duration: \(field) must be a finite number in \(range.lowerBound)...\(range.upperBound) seconds"
                ])
        }
        return Int(seconds * 1000)
    }

    func attentionActionRefusal(
        action: String,
        body: [String: JSONValue],
        turn: Turn, context: MacOperationContext
    ) async -> MacControlResult? {
        if let continuation = turn.macContinuation, let refusal = continuation.refusal(context: context) {
            return MacControlResult(ok: false, action: action,
                output: .object(continuation.refusalOutput(refusal)), error: "continuation_unavailable",
                durationMs: 0)
        }
        let sessionId = body["attention_session"]?.stringValue
        let userSequence = body["attention_user_sequence"]?.integerValue.flatMap(Int.init(exactly:)).map(Int64.init)
        switch await attentionStore.permissionForAction(
            sessionId: sessionId,
            observedUserSequence: userSequence,
            now: now()
        , context: context) {
        case .allowed:
            return nil
        case .refused(let reason, let message, let current):
            var output: [String: JSONValue] = [
                "ok": .bool(false),
                "status": .string(reason.rawValue),
                "error": .string(message),
                "attention": current?.toJSON() ?? .null,
            ]
            if reason == .deadline { output["timed_out"] = .bool(true) }
            return MacControlResult(
                ok: false,
                action: action,
                output: .object(output),
                error: message,
                durationMs: 0,
                httpStatus: reason == .deadline ? 408 : 409
            )
        }
    }

}
