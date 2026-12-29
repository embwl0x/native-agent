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
        case .malformedResponse, .emptyCompletion: return .invalidProviderResponse
        case .routingUnavailable, .noModel: return .routingUnavailable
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
            fix = "The judgment account needs sign-in. Read \(account), then ask the user to reconnect it on the Mac under Providers → Accounts using Add key or Sign in."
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
                  model: model, surface: surface, validationDetail: recovery)
        }
    }

    public func judgmentAdmission() async throws -> ModelAdmission {
        do {
            let snapshot = try await ProviderRouter().checkedRoutingSnapshot()
            return try Self.judgmentRoute(in: snapshot).admission.modelAdmission
        } catch let failure as AfterTurnMemoryFailure {
            throw failure
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw AfterTurnMemoryFailure(reason: .routingUnavailable,
                recovery: Self.judgmentRecovery(.routingUnavailable, surface: "memory", detail: ProviderFailure.diagnosticDescription(error)),
                model: nil, surface: "memory")
        }
    }

    static func judgmentRoute(admitted: ModelAdmission) -> JudgmentRoute {
        let surface = canonicalRoutingSurface("memory")
        return JudgmentRoute(surface: surface, admission: TurnRouteAdmission(routingSurface: surface, modelId: admitted.model,
            reasoningEffort: admitted.reasoningEffort, providerId: admitted.provider, serviceTier: admitted.serviceTier))
    }

    static func judgmentRoute(in snapshot: ProviderRoutingSnapshot) throws(AfterTurnMemoryFailure) -> JudgmentRoute {
        do {
            let admission = try snapshot.memoryJudgmentAdmission()
            return JudgmentRoute(surface: admission.routingSurface, admission: admission)
        } catch {
            throw AfterTurnMemoryFailure(reason: .routingUnavailable,
                recovery: judgmentRecovery(.routingUnavailable, surface: "memory", detail: error.localizedDescription),
                model: nil, surface: "memory")
        }
    }

    private actor RulesCache {
        private var preparing: [String: [ContinuationOnce<Void>]] = [:]

        private func opened(_ key: String) -> [String] {
            UserDefaults.standard.stringArray(forKey: key) ?? []
        }

        func prepare(_ key: String, fingerprint: String, warm: @Sendable () async -> Bool) async {
            if opened(key).contains(fingerprint) { return }
            if preparing[fingerprint] != nil {
                let waiter = ContinuationOnce<Void>()
                preparing[fingerprint]?.append(waiter)
                await waiter.wait(cancellingWith: ())
                return
            }
            preparing[fingerprint] = []
            if await warm() {
                UserDefaults.standard.set(Array((opened(key) + [fingerprint]).suffix(32)), forKey: key)
            }
            for waiter in preparing.removeValue(forKey: fingerprint) ?? [] { waiter.resume(()) }
        }
    }

    private static let rulesCache = RulesCache()

    private static func judgmentInput(rules: String, prompt: String)
        -> (head: [LLMMessage], evidence: String, standingBlock: String) {
        guard let standing = EvidenceFrame.leading([EvidenceFrame.standingMemories], in: prompt) else {
            return ([.system(rules), .user("The evidence follows in the next message. If no next message is present, reply only: ready.")], prompt, "")
        }
        let block = String(prompt[..<standing.end])
        let head: [LLMMessage] = [.system(rules),
            .user("Standing memories and exchange evidence follow in two messages. If only standing memories follow, reply only: ready."),
            .user(block)]
        return (head, String(prompt[standing.end...]), block)
    }

    func judgedText(prompt: String, system: SystemPromptSegments,
                    purpose: String, policyScope: LLMCall.MemoryPolicyScope, route: JudgmentRoute,
                    call heldCall: LLMCall? = nil, correction: Bool = false) async throws -> String {
        let text: String
        do {
            try Task.checkCancellation()
            var call = heldCall ?? LLMCall(turn: nil, surface: route.surface, purpose: purpose)
            call.surface = route.surface
            call.purpose = purpose
            call.admission = try route.admission.modelAdmission
            call.systemSegments = system
            call.memoryPolicyScope = policyScope
            let client = makeLLMClient()
            let rules = system.combined
            if !correction, rules.utf8.count >= 8_192, ChatGPTTransport.cachesOnlyWholeEarlierInputs(route.admission.providerId) {
                let input = Self.judgmentInput(rules: rules, prompt: prompt)
                let model = route.model
                call.systemSegments = nil
                let sent = call
                let ask: @Sendable ([LLMMessage], LLMCall) async throws -> String = { messages, request in
                    try await LLMMessageStreamEvent.reply(
                        collecting: { held in client.streamMessages(messages: messages, system: "Judge by the rules in the first message.", model: model, tools: nil, call: held) },
                        using: LLMCallTraceRecorder(), call: request)
                }
                let scope = model + "\u{0}" + policyScope.rawValue + "\u{0}" + rules
                let key = "memory.rules." + SHA256Hex.of(utf8: scope) + (input.standingBlock.isEmpty ? "" : ".standing")
                let fingerprint = SHA256Hex.of(utf8: scope + "\u{0}" + input.standingBlock)
                await Self.rulesCache.prepare(key, fingerprint: fingerprint) {
                    var opening = sent
                    opening[LLMCallTraceRecorder.MemoryHead.self] = true
                    return (try? await ask(input.head, opening)) != nil
                }
                try Task.checkCancellation()
                text = try await ask(input.head + [.user(input.evidence)], sent)
            } else {
                text = try await client.complete(
                    prompt: prompt, system: rules, model: route.model, tools: nil,
                    call: call)
            }
        } catch {
            let cause = ProviderFailure.classify(error)
            throw route.failed(Self.reason(error, cause: cause), recovery: ProviderFailure.diagnosticDescription(error))
        }
        return text
    }

    static func settledObject<T: Sendable>(text: String, route: JudgmentRoute, call: LLMCall,
        parse: @escaping @Sendable ([String: JSONValue]) throws -> T) async throws -> T {
        return try await settle { () async throws(AfterTurnMemoryFailure) -> T in
            do {
                let fields = try JSONValue.decodeCompletion(text, as: [String: JSONValue].self)
                return try parse(fields)
            } catch {
                let complaint = (error as? AfterTurnMemoryFailure)?.recovery ?? String(describing: error)
                let failure = (error as? AfterTurnMemoryFailure) ?? route.failed(.invalidJSON, recovery: complaint)
                TurnTraceBus.fire(TurnTraceEvent(turnId: call.turn?.id ?? TurnTraceContext.turnId ?? "unknown",
                    kind: "memory.rejected", sessionId: call.session, surface: route.surface,
                    payload: .object(["purpose": .string(call.purpose), "reason": .string(failure.reason.rawValue),
                        "complaint": .string(TurnTraceRedactor.redactText(complaint))]), turn: call.turn))
                throw failure
            }
        }
    }
}
