import Foundation
import NativeAgentCore
import MindCore
import ProviderRouting
import NativeAgentShared
import SenseCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment.swift` | Resolve judgment routes, invoke the provider and map failures |

public struct MindMemoryJudgment: MemoryManaging {
    let makeLLMClient: @Sendable () -> any LLMClient
    let relevanceCache = RecallJudgmentCache()

    public init(makeLLMClient: @escaping @Sendable () -> any LLMClient) {
        self.makeLLMClient = makeLLMClient
    }

    static func reason(_ error: Error, cause: ProviderFailure?) -> AfterTurnMemoryFailure.Reason {
        if Task.isCancelled || error is CancellationError { return .cancelled }
        if (error as? ProviderFailure.Diagnostic)?.deadlineExpired == true { return .deadline }
        if let error = error as? URLError, error.code == .timedOut { return .deadline }
        switch cause {
        case .authExpired: return .authExpired
        case .codexCLISessionExpired: return .codexCLISessionExpired
        case .rateLimited: return .rateLimited
        case .quotaExceeded, .billingNotConfigured: return .provider
        case .overloaded: return .overloaded
        case .contextTooLong: return .contextTooLong
        case .network, .offline: return .network
        case .noReply: return .deadline
        case .outputLimit: return .outputLimit
        case .refused: return .refused
        case .requestRejected: return .requestRejected
        case .malformedResponse: return .invalidProviderResponse
        case .routingUnavailable: return .routingUnavailable
        case .modelUnavailable: return .modelUnavailable
        case nil: return .provider
        }
    }

    static func judgmentRecovery(_ reason: AfterTurnMemoryFailure.Reason, surface: String, detail: String? = nil) -> String {
        let group = (ProviderSurfaceGroups.group(for: surface) ?? ProviderSurfaceGroups.chat).id
        let model = "app {action:\"setting.get\",args:{setting:\"providers.\(group)_model\"}}"
        let account = "app {action:\"setting.get\",args:{setting:\"providers.\(group)_account\"}}"
        let fix: String
        switch reason {
        case .cancelled:
            fix = "The judgment was cancelled. Leave it stopped; no settings repair is indicated."
        case .invalidJSON, .missingSections, .invalidCaring, .invalidAffect, .invalidMemories, .invalidCares,
             .invalidProviderResponse:
            fix = """
                The judgment did not return its required JSON shape (\(reason.rawValue)); do not treat it as an empty judgment. Inspect the selected \
                model with \(model); repair its structured response before relying on another pass.
                """
        case .contextTooLong:
            fix = """
                The judgment input exceeds the selected model's window. Shorten the query or select a larger-window model through \(model); repeating \
                the same input will not fix it.
                """
        case .authExpired, .codexCLISessionExpired:
            fix = "The judgment account needs sign-in. Read \(account), then reconnect it in Providers → Accounts using Add key or Sign in."
        case .routingUnavailable:
            fix = "The saved judgment route is unavailable. Read \(account) and repair the reported routing error before another pass."
        case .modelUnavailable:
            fix = "The selected judgment model is unavailable. Read \(model) and select a model served by its account."
        case .trustUnavailable:
            fix = """
                The saved Trust policy could not be read or validated. Preserve its bytes and repair Trust before another judgment; a model change \
                cannot repair authority storage.
                """
        case .network:
            fix = "The judgment connection failed. Restore network access before requesting another pass; \(account) identifies its provider."
        case .rateLimited, .overloaded, .deadline:
            fix = """
                The provider could not complete this judgment (\(reason.rawValue)). Leave the result unresolved; \(model) shows the model choice if a \
                different supported route is needed.
                """
        case .refused:
            fix = """
                The provider refused this judgment. Leave it unresolved; offer an allowed alternative or stop, without rephrasing or splitting to \
                bypass refusal.
                """
        case .outputLimit:
            fix = """
                The judgment reached its output limit. Leave it unresolved; reduce the judgment input or use a model with a larger output allowance \
                before another pass.
                """
        case .requestRejected:
            fix = "The provider rejected this judgment request. Leave it unresolved; correct the reported request error before another pass."
        case .provider:
            fix = "The judgment provider failed. Read \(account), then resolve the reported provider cause before another pass."
        }
        return detail.map { $0 + " " + fix } ?? fix
    }

    struct JudgmentRoute: Sendable {
        let surface: String
        let admission: TurnRouteAdmission
        var model: String { admission.modelId }

        func failed(_ reason: AfterTurnMemoryFailure.Reason, recovery: String? = nil) -> AfterTurnMemoryFailure {
            .init(reason: reason, recovery: MindMemoryJudgment.judgmentRecovery(reason, surface: surface, detail: recovery),
                  model: model, surface: surface)
        }
    }

    /// The account is the route's provider id, so switching accounts for the same model changes the key.
    public func judgmentRouteKey() async -> String? {
        guard let route = try? await Self.judgmentRoute() else { return nil }
        return MemoryManagerLane.fingerprint([route.surface, route.admission.providerId ?? "", route.model])
    }

    static func judgmentRoute() async throws -> JudgmentRoute {
        let snapshot = try await SwiftNativeProviderRouting().checkedRoutingSnapshot()
        let surface = snapshot.pinnedModels["memory"] != nil || snapshot.activeProviders["memory"] != nil ? "memory" : "chat"
        return try JudgmentRoute(surface: surface, admission: snapshot.routeAdmission(
            for: surface, choice: nil, inheritChat: surface == "chat"))
    }

    /// Stop interrupts unfinished provider work. A returned reply belongs to
    /// settlement, even when cancellation arrives with that reply.
    func judgedText(prompt: String, system: SystemPromptSegments, purpose: String,
                            policyScope: LLMCall.MemoryPolicyScope, route: JudgmentRoute,
                            call heldCall: LLMCall? = nil) async throws -> String {
        let text: String
        do {
            try Task.checkCancellation()
            var call = heldCall ?? LLMCall(turn: nil, surface: route.surface, purpose: purpose)
            call.surface = route.surface
            call.purpose = purpose
            call.admission = try route.admission.modelAdmission
            call.systemSegments = system
            call.memoryPolicyScope = policyScope
            text = try await makeLLMClient().complete(
                prompt: prompt, system: system.combined, model: route.model, tools: nil,
                call: call)
        } catch {
            let cause = ProviderFailure.classify(error)
            throw route.failed(Self.reason(error, cause: cause), recovery: ProviderFailure.diagnosticDescription(error))
        }
        return text
    }

    /// A memory statement over the bound is sent back once to be said in one sentence; at most two per judgment. A reply that is not an object with a
    /// memories array is returned untouched for the ordinary checks to judge.

    static func settledObject<T: Sendable>(text: String, route: JudgmentRoute, call: LLMCall,
        parse: @escaping @Sendable ([String: JSONValue]) throws -> T) async throws -> T {
        let result: Result<T, AfterTurnMemoryFailure> = await settle {
            do {
                let fields = try JSONValue.decodeCompletion(text, as: [String: JSONValue].self)
                return .success(try parse(fields))
            } catch {
                let complaint = (error as? AfterTurnMemoryFailure)?.recovery ?? String(describing: error)
                let failure = (error as? AfterTurnMemoryFailure) ?? route.failed(.invalidJSON, recovery: complaint)
                TurnTraceBus.fire(TurnTraceEvent(turnId: call.turn?.id ?? TurnTraceContext.turnId ?? "unknown",
                    kind: "memory.rejected", sessionId: call.session, surface: route.surface,
                    payload: .object(["purpose": .string(call.purpose), "reason": .string(failure.reason.rawValue),
                        "complaint": .string(TurnTraceRedactor.redactText(complaint))]), turn: call.turn))
                return .failure(failure)
            }
        }
        return try result.get()
    }
}
