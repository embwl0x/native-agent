import SenseCore
import MindCore
import ProviderRouting
import Foundation
import NativeAgentShared
import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatToolOutcome+DispatchSettlement.swift` | `ChatToolOutcome`: Share exact classification; preserve effect and repair evidence. |

extension ChatToolOutcome {
    static let genericFailureCodes: Set<String> = ["failed", "error", "dispatch_error", "tool_failed"]

    public static func normalizedFailure(_ output: JSONValue, tool: String? = nil, throughAppDoor: Bool = false) -> JSONValue {
        let reply = ToolResult(output)
        if reply.executionUnconfirmed { return output }
        guard !outputLooksSuccessful(reply.payload, verdict: reply.outcome),
              !isWaitingApproval(reply.payload), !reply.isWaitingInteraction,
              !InlineInteractionNeed.isWaiting(reply.payload),
              case .object(var object) = output else { return output }
        let owned: [String: JSONValue] = if case .object(let inner)? = object["result"] { inner } else { [:] }
        func text(_ key: String, in fields: [String: JSONValue]? = nil) -> String? {
            (fields ?? object)[key]?.trimmedString
        }
        func isCode(_ value: String) -> Bool {
            value.count <= 80 && value.range(of: "^[a-z][a-z0-9_]*$", options: .regularExpression) != nil
        }
        func explanations(_ value: JSONValue?) -> [String] {
            switch value {
            case .string(let raw):
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? [] : [value]
            case .object(let detail):
                return ["message", "text", "detail", "error", "reason", "content", "result", "output"].flatMap { explanations(detail[$0]) }
            case .array(let values):
                return values.flatMap { explanations($0) }
            default: return []
            }
        }
        let oldReason = text("reason")
        let inner: String? = if case .object(let detail)? = object["detail"], case .string(let error)? = detail["error"] { error } else { nil }
        let genericCodes = genericFailureCodes
        let suppliedCodes: [String] = [object, owned].flatMap { (fields: [String: JSONValue]) -> [String] in
            ["failure_code", "error_code", "errorCode", "code"].compactMap { text($0, in: fields) }
        }
        let domainCodes: [String] = [oldReason, text("error"), inner, text("reason", in: owned), text("error", in: owned)].compactMap { $0 }.filter(isCode)
        let ownReason: String? = oldReason.flatMap { isCode($0) && !genericCodes.contains($0) ? $0 : nil }
        let allCodes: [String] = suppliedCodes + domainCodes
        let namedCode: String? = allCodes.first { !genericCodes.contains($0) }
        let anyCode: String? = suppliedCodes.first ?? domainCodes.first
        let namedStatus: String? = text("status").flatMap { isCode($0) && !genericCodes.contains($0) ? $0 : nil }
        let code: String = ownReason ?? namedCode ?? namedStatus ?? anyCode ?? "tool_failed"
        let candidates = ["message", "spoken", "text", "detail", "summary", "output", "error", "content", "result", "fix", "recovery_hint",
            "hint"].flatMap { explanations(object[$0]) }
        let exit = [object["exit_code"], object["exitCode"]].lazy.compactMap { value -> Int? in
            if case .int(let code)? = value { return Int(code) }
            if case .double(let code)? = value { return Int(exactly: code) }
            return nil
        }.first
        var processFailure: String?
        if let stderr = text("stderr") {
            let tail = String(stderr.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n").suffix(600))
            processFailure = (exit.map { "The command exited with code \($0). " } ?? "") + "Its stderr ends: " + tail
        } else if let exit, exit != 0 {
            processFailure = "The command exited with code \(exit) and wrote nothing to stderr."
        }
        let named = tool ?? text("tool")
        let effects = text("effects") ?? (object["effects_unknown"] == .bool(true) ? "unknown"
            : object["not_run_status"] != nil || named.map { AgentWorkspaceEnvironment.readTools.contains($0) } == true
                ? "none" : "unknown")
        let explained: String? = candidates.first { !isCode($0) && $0 != code }
            ?? oldReason.flatMap { isCode($0) || $0 == code ? nil : $0 }
        let message = explained ?? processFailure
            ?? (genericCodes.contains(code) ? "The action supplied no explanation." : "The action answered \(code), with no words of its own.")
        object["failure_code"] = .string(code)
        if oldReason == nil || oldReason.map(isCode) == true { object["reason"] = .string(code) }
        let hasExplanation = ["detail", "message", "summary"].contains { text($0) != nil }
            || oldReason.map { !isCode($0) && $0 != code } == true
        if object["message"] == nil, !hasExplanation { object["message"] = .string(message) }
        if object["argument_path"] == nil { object["argument_path"] = .null }
        if object["accepted"] == nil { object["accepted"] = .null }
        if object["effects"] == nil { object["effects"] = .string(effects) }
        if effects == "none", reply.outcome == .failed, object["status"] == nil, object["state"] == nil {
            object["status"] = .string("failed")
        }
        if object["remedy"] == nil || object["remedy"] == .null {
            object["remedy"] = nil
            let door = throughAppDoor
            let argument = text("argument_path")
            let correction = effects == "none" && argument != nil
            let instruction = text("fix") ?? text("recovery_hint") ?? text("hint")
            if let tap = text("tap") {
                object["remedy"] = Repair.why(owner: text("owner") ?? named ?? "This action", tap: tap, instruction: instruction)
            } else if case .object? = object["next_call"], let supplied = object["next_call"] {
                object["remedy"] = .object([
                    "kind": .string(correction ? "correct_arguments" : "inspect"),
                    "instruction": .string(instruction ?? (effects == "none" ? argument.map { "Correct \($0); use next_call." } : nil) ?? "Use next_call."),
                    "next_call": door ? ToolNameAliases.appPointer(supplied) : supplied,
                ])
            }
        }
        return .object(object)
    }

    public static func failure(error: any Error, tool: String? = nil) -> JSONValue { failure(error, tool: tool, stating: nil) }

    public static func failure(error: any Error, tool: String? = nil, effects: ToolFailureError.Effects) -> JSONValue {
        failure(error, tool: tool, stating: effects)
    }

    private static func failure(_ error: any Error, tool: String?, stating effects: ToolFailureError.Effects?) -> JSONValue {
        if let back = error as? SkillRunContext.HandBack { return SkillRunContext.handBack(back.why) }
        let evidence = error as? ToolFailureError
        let sense = error as? SenseFailure
        let status = evidence?.status.rawValue ?? sense?.status ?? (error is CancellationError ? "cancelled" : "failed")
        let code = evidence?.failureCode
            ?? sense?.code ?? (error as? AutonomyGateError)?.notRunStatus.rawValue
            ?? (error as? AgentCommunicationError)?.code ?? (status == "failed" ? "dispatch_error" : status)
        func rendered(_ text: String) -> String {
            String(TurnTraceRedactor.redactText(text)
                .replacingOccurrences(of: NSHomeDirectory(), with: "~").prefix(2_000))
        }
        let message = if error is CancellationError { "The action was cancelled." }
            else { errorMessage(error) }
        var object: [String: JSONValue] = sense?.failureEvidence(render: rendered) ?? [
            "status": .string(status),
            "failure_code": .string(code),
            "reason": .string(code),
            "detail": .string(message),
        ]
        if let effects { object["effects"] = .string(effects.rawValue) }
        if let evidence {
            object.merge(evidence.failureEvidence(defaultCode: code)) { _, owned in owned }
            object["accepted"] = evidence.accepted.map { .string(ChatSecretRedactor.redactText($0)) } ?? .null
        }
        if let refusal = error as? AgentConversationStore.Failure { object["effects"] = .string(refusal.effects.rawValue) }
        if error is AgentWorkspaceFailure { object["effects"] = .string("none") }
        if let refusal = error as? PartError {
            object["effects"] = .string("none")
            if case .notFound = refusal { object["execution"] = .string("not_run") }
        }
        if let chrome = error as? ChromeControlRuntimeError {
            if case .disconnected = chrome { object["failure_code"] = .string("chrome_disconnected") }
            if let effects = chrome.failureEffects { object["effects"] = .string(effects.rawValue) }
            if let remedy = chrome.remedy { object["remedy"] = remedy }
            object.merge(chrome.stages) { named, _ in named }
            if case .outcomeUnknown = chrome { object["effects_unknown"] = .bool(true) }
        }
        if status == "cancelled" {
            if object["effects"] == nil { object["effects"] = .string("unknown") }
            if object["remedy"] == nil || object["remedy"] == .null {
                object["remedy"] = Repair.terminal(instruction: "Do not repeat the cancelled action automatically.")
            }
        }
        if let recovery = (error as? LocalizedError)?.recoverySuggestion,
           !recovery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            object["hint"] = .string(ChatSecretRedactor.redactText(recovery))
        }
        if let gate = error as? AutonomyGateError {
            object["checker"] = .string("autonomy_gate")
            if case .toolDenied(let reason, let remedy) = gate {
                if let remedy { object["remedy"] = remedy }
                object["gate_reason"] = .string(ChatSecretRedactor.redactText(reason))
            }
            if case .approvalFilingFailed(let cause) = gate {
                object["reason"] = .string(ToolNotRunStatus.approvalFilingFailed.rawValue)
                object["gate_reason"] = .string(ChatSecretRedactor.redactText(cause))
                object["remedy"] = Repair.remedy(owner: "approval inbox", nextCall: .object([
                    "tool": .string("app"), "input": .object(["page": .string("inbox")])]), tap: nil,
                    instruction: "Inspect retained cards and repair the reported save failure before another request; do not repeat completed effects.")
            }
            return normalizedFailure(gate.notRunStatus.reporting(.object(object)), tool: tool)
        }
        return normalizedFailure(.object(object), tool: tool)
    }

    package enum CognitiveResult: String, Sendable, Equatable {
        case succeeded
        case failed
        case unknown
    }

    package static func statusWord(_ output: JSONValue, verdict: ExactResultClass? = nil) -> String {
        let reply = ToolResult(output)
        let result = verdict ?? reply.outcome
        return result == .succeeded ? "ok" : result.isFailure ? "failed" : "unknown"
    }

    package static func outputLooksSuccessful(_ output: JSONValue, verdict: ExactResultClass? = nil) -> Bool {
        let reply = ToolResult(output)
        if reply.executionUnconfirmed { return false }
        switch verdict ?? reply.outcome {
        case .unknown:
            guard case .object(let object) = output, case .string(let status)? = object["status"] else { return true }
            guard status.lowercased() == reply.status else { return true }
            return !reply.said("skipped") && !reply.said("needs_input")
        case let result: return !result.isFailure
        }
    }

    public static func wasCancelled(_ output: JSONValue) -> Bool {
        let reply = ToolResult(output)
        return reply.outcome == .cancelled
    }

    public static func isWaitingApproval(_ output: JSONValue) -> Bool {
        let reply = ToolResult(output)
        guard case .object(let object) = output else { return false }
        if object["not_run_status"] == .string("approval_filed") { return true }
        if let result = object["result"], isWaitingApproval(result) { return true }
        guard case .string? = object["status"] else { return false }
        return reply.said("waiting_approval")
            || reply.said("awaiting_approval")
            || reply.said("pending_approval")
    }

    public static func isWaitingOnPerson(_ output: JSONValue, verdict: ExactResultClass? = nil) -> Bool {
        let reply = ToolResult(output)
        return isWaitingApproval(reply.payload)
            || (verdict.map { isWaitingInteraction(reply.payload, verdict: $0) } ?? reply.isWaitingInteraction)
    }

    public static func neverRan(_ output: JSONValue) -> Bool {
        let reply = ToolResult(output)
        guard case .object(let object) = output else { return false }
        if case .string? = object["status"],
           reply.said("skipped") {
            return true
        }
        return object["execution"] == .string("not_run")
            || (reply.outcome == .cancelled && reply.effects == ToolFailureError.Effects.none)
            || object["held_for_results"] == .bool(true) || object["not_offered"] == .bool(true)
    }

    public static func effectsUnknown(_ output: JSONValue) -> Bool {
        let reply = ToolResult(output)
        guard case .object(let object) = output else { return false }
        return reply.effects == .unknown || object["effects_unknown"] == .bool(true)
    }

    static func refusedBeforeAnythingRan(_ output: JSONValue) -> Bool {
        let levels = failedWithoutEffect(output)
        return !levels.isEmpty && (refusedOverTheCall(output) || neverRan(output) || levels.contains { $0["execution"] == .string("not_run") })
    }

    static func refusedOverTheCall(_ output: JSONValue) -> Bool {
        failedWithoutEffect(output).contains {
            guard $0["status"] != .string(ToolFailureError.Status.refused.rawValue) else { return true }
            return $0["argument_path"]?.nonblankString != nil
                || $0["remedy"]?.objectValue?["kind"] == .string(ToolFailureError.Recovery.correctArguments.rawValue)
        }
    }

    private static func failedWithoutEffect(_ output: JSONValue) -> [[String: JSONValue]] {
        let reply = ToolResult(output), fields = output.objectValue ?? [:], own = fields["result"]?.objectValue ?? [:]
        let effects = reply.effects ?? own["effects"]?.stringValue.map(ToolFailureError.Effects.init(reported:))
        return reply.outcome.isFailure && effects == ToolFailureError.Effects.none ? [fields, own] : []
    }

    package static func cognitiveResult(tool: String, output: JSONValue) -> CognitiveResult {
        let reply = ToolResult(output)
        let resultClass = reply.outcome
        if isDeterministicRefusal(output) || refusedBeforeAnythingRan(output) {
            return .unknown
        }
        if ToolCausalBoundary.hasCanonicalMotorOwner(tool: tool) {
            guard ToolCausalBoundary.motorReference(tool: tool, output: output)?.ownerActionID == nil else {
                return .unknown
            }
            switch resultClass {
            case .failed, .refused, .timeout: return .failed
            case .cancelled, .succeeded, .unknown: return .unknown
            }
        }
        switch resultClass {
        case .succeeded: return .succeeded
        case .failed, .refused, .timeout: return .failed
        case .cancelled: return .unknown
        case .unknown: return .unknown
        }
    }

    package static let failureDetailLimit = 200

    package static func failureDetail(_ output: JSONValue) -> String? {
        guard case .object(let object) = output else {
            if case .string(let text) = output { return boundedDetail(text) }
            return nil
        }
        var parts: [String] = []
        func take(_ key: String, label: String? = nil, from fields: [String: JSONValue]? = nil) {
            guard let text = (fields ?? object)[key]?.scalarText else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let rendered = label.map { "\($0)=\(trimmed)" } ?? trimmed
            guard !parts.contains(rendered), !parts.contains(trimmed) else { return }
            parts.append(rendered)
        }
        take("errorDetail")
        take("error_code", label: "code")
        take("errorCode", label: "code")
        take("failure_code", label: "code")
        take("code", label: "code")
        for key in ["errorDetail", "detail", "error"] {
            if let failure = object[key]?.objectValue {
                take("code", label: "code", from: failure)
                take("message", from: failure)
            }
        }
        if object["reason"] != object["failure_code"] { take("reason") }
        take("status", label: "status")
        take("message")
        take("error")
        take("detail")
        take("fix", label: "fix")
        guard !parts.isEmpty else { return nil }
        return boundedDetail(parts.joined(separator: " | "))
    }

    package static func failureDetail(error: any Error) -> String {
        failureDetail(failure(error: error)) ?? "The tool failed."
    }

    package static func receiptFailureClass(_ output: JSONValue, verdict: ExactResultClass? = nil) -> String {
        let reply = ToolResult(output)
        switch verdict ?? reply.outcome {
        case .cancelled: return "result_cancelled"
        case .timeout: return "result_timeout"
        case .failed, .refused: return "result_failed"
        case .succeeded, .unknown: return "result_failure_envelope"
        }
    }

    private static func boundedDetail(_ raw: String) -> String? {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        let redacted = ChatSecretRedactor.redactText(collapsed)
        guard redacted.count > failureDetailLimit else { return redacted }
        return String(redacted.prefix(failureDetailLimit)) + "…"
    }

    private static func isDeterministicRefusal(_ output: JSONValue) -> Bool {
        let reply = ToolResult(output)
        guard case .object(let object) = output else { return false }
        if case .bool(true)? = object["requires_approval"] ?? object["requiresApproval"] {
            return true
        }
        if case .bool(true)? = object["permission_denied"] ?? object["permissionDenied"] {
            return true
        }
        if case .string(let rawCode)? = object["error_code"] ?? object["errorCode"] {
            let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let neutralCodes: Set<String> = [
                "approval_required",
                "bad_input",
                "file_not_found", "wrong_path_kind",
                "not_loaded",
                "path_not_allowed",
                "permission_denied",
                "policy_denied",
                "security_denied",
                "unsupported",
            ]
            if neutralCodes.contains(code) { return true }
        }
        if case .string? = object["status"] {
            if reply.said("awaiting_approval")
                || reply.said("blocked")
                || reply.said("pending_approval") {
                return true
            }
            if reply.said("denied"),
               object["decision"] != nil
                || object["reasons"] != nil
                || object["capabilities"] != nil {
                return true
            }
        }
        return false
    }
}
