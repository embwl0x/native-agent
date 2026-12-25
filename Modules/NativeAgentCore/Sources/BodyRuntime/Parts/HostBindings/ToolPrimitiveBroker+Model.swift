import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `ToolPrimitiveBroker+Model.swift` | Nested model calls and their effects: the turn's own model, at the lighter effort a part asks for where the model offers one, with the pictures a part hands it; `sets_off` puts the one question about what a step sets off |

extension ModelAdmission {
    func thinking(atMost asked: String) -> ModelAdmission? {
        let order = REASONING_EFFORT_OPTIONS.dropFirst()
        guard let wanted = order.firstIndex(of: asked) else { return nil }
        let offered = (capabilities?.thinkingLevels ?? []).compactMap { order.firstIndex(of: $0) }
        guard let level = offered.filter({ $0 >= wanted }).min(),
              reasoningEffort.flatMap({ order.firstIndex(of: $0) }).map({ level < $0 }) ?? true else { return self }
        var lighter = ModelAdmission(provider: provider, model: model, reasoningEffort: order[level], serviceTier: serviceTier)
        lighter.capabilities = capabilities
        return lighter
    }
}

extension LLMCall {
    func thought(_ messages: [LLMMessage], system: String, model: String, client: any LLMClient) async throws -> (String, LLMToolBoundaryReason?) {
        try await answered { call -> (String, LLMToolBoundaryReason?) in
            var reply = ""
            var cut: LLMToolBoundaryReason?
            let input = messages.map { LLMMessage(role: $0.role, content: TurnPictures.reading($0.content, by: call.turn)) }
            for try await event in client.streamMessages(messages: input, system: system, model: model, tools: nil, call: call) {
                switch event {
                case .textDelta(let text): reply += text
                case .toolBoundary(let reason): cut = cut ?? reason
                default: break
                }
            }
            return (reply, cut)
        }
    }
}

extension ToolPrimitiveBroker {
    private static let messageForm = "[{role: user|assistant|system, content: string or [{text}|{image: a picture this turn was shown}]}]"

    func model(_ args: [String: JSONValue], host: any OwnedProgramToolHost, profile: (any OwnedProgramHostProfile)?,
        execution: OwnedProgramExecution) async throws -> JSONValue {
        var effects = ToolFailureError.Effects.none
        do {
        let purpose = try text(args, "purpose").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !purpose.isEmpty else { throw Self.inputFailure("missing_model_purpose", field: "purpose",
            accepted: "a nonempty string describing why this model call is needed") }
        if args["tools"] == nil, args["surface"] == nil,
           execution.turn?.client == nil || execution.turn?.admission == nil {
            var admitted = execution
            admitted.turn = try await host.admitModel(turn: execution.turn)
            guard admitted.turn?.client != nil, admitted.turn?.admission != nil else {
                throw SenseFailure(code: "unavailable", message: "The part host did not admit a model and client for model.call.")
            }
            return try await self.model(args, host: host, profile: profile, execution: admitted)
        }
        var args = args
        var messages: [LLMMessage]
        if let judged = args["sets_off"]?.objectValue {
            guard Set(args.keys) == ["purpose", "sets_off"], case .array(let steps)? = judged["steps"], !steps.isEmpty,
                  let window = judged["window"]?.stringValue, judged["image"] == nil || judged["image"]?.stringValue != nil else {
                throw Self.inputFailure("invalid_model_input", field: "sets_off",
                    accepted: "{steps: [{step, does}], window: string, image?: a picture this turn was shown}, with purpose alone beside it")
            }
            messages = try SetsOffJudge.asking(steps: steps, window: window,
                picture: try judged["image"]?.stringValue.map { try host.picture($0, execution: execution) })
            args["schema"] = SetsOffJudge.schema
            args["effort"] = .string("low")
        } else if args["prompt"] != nil, args["messages"] == nil { messages = [.user(try text(args, "prompt"))] }
        else if args["prompt"] == nil, case .array(let rows)? = args["messages"], !rows.isEmpty {
            messages = try rows.map { row in
                let fields = Parts.fields(row)
                guard let role = LLMMessage.Role(rawValue: try text(fields, "role")) else {
                    throw Self.inputFailure("invalid_model_message", field: "messages", accepted: Self.messageForm)
                }
                guard case .array(let blocks)? = fields["content"] else {
                    return LLMMessage(role: role, content: [.text(try text(fields, "content"))])
                }
                return LLMMessage(role: role, content: try blocks.map { block in
                    let block = Parts.fields(block)
                    if block.count == 1, let words = block["text"]?.stringValue { return .text(words) }
                    guard block.count == 1, let picture = block["image"]?.stringValue else {
                        throw Self.inputFailure("invalid_model_message", field: "messages", accepted: Self.messageForm)
                    }
                    return try host.picture(picture, execution: execution)
                })
            }
        } else { throw Self.inputFailure("invalid_model_input", field: "prompt/messages",
            accepted: "a string prompt, a nonempty messages array or sets_off, exclusively") }
        if args["sets_off"] == nil, let schema = args["schema"] {
            messages.append(.user(try completionPolicy("authored-thought", arguments: [
                try schema.serialize(pretty: false)])))
        }
        let signal = Parts.fields(execution.input ?? .null)["signal"]
        let suffix = if case .string(let signal)? = signal { [signal] } else { [String]() }
        let auditPurpose = (["ability", abilityID, purpose] + suffix).joined(separator: ":")
        let toolNames = try Parts.declaredStrings(args["tools"], name: "model.call tools")
        let surface = args["surface"]?.stringValue
        if args["effort"] != nil, surface != nil || args["tools"] != nil {
            throw Self.inputFailure("invalid_model_effort", field: "effort", accepted: "a call without tools or surface, which think as their own route says")
        }
        if args["surface"] != nil, surface?.isEmpty != false {
            throw Self.inputFailure("invalid_model_surface", field: "surface", accepted: "a nonempty existing model-routing surface")
        }
        if let surface, !MODEL_SURFACES.contains(canonicalRoutingSurface(surface)) {
            throw Self.inputFailure("unknown_model_surface", field: "surface", accepted: MODEL_SURFACES.sorted().joined(separator: ", "))
        }
        var thinking = execution.turn
        if let asked = args["effort"] {
            guard let effort = asked.stringValue, let lighter = thinking?.admission?.thinking(atMost: effort) else {
                throw Self.inputFailure("invalid_model_effort", field: "effort",
                    accepted: REASONING_EFFORT_OPTIONS.dropFirst().joined(separator: ", "))
            }
            thinking?.admission = lighter
        }
        let turn = thinking
        let (reply, cut) = try await { () async throws -> (String, LLMToolBoundaryReason?) in
            if args["tools"] != nil || args["surface"] != nil {
                guard let profile else {
                    throw SenseFailure(code: "unavailable", message: "model.call with tools or a surface requires the part's restricted host.")
                }
                let thought = await host.think(messages: messages, tools: toolNames, surface: surface, host: profile, execution: execution,
                    purpose: auditPurpose)
                effects = thought.effects
                return (try thought.output.get(), nil as LLMToolBoundaryReason?)
            }
            guard let client = turn?.client, let model = turn?.admission?.model else {
                throw SenseFailure(code: "unavailable", message: "model.call needs the part run's admitted model.")
            }
            var call = LLMCall(turn: turn, surface: execution.surface, purpose: auditPurpose)
            call.preview = execution.preview
            return try await call.thought(messages, system: purpose, model: model, client: client)
        }()
        if let cut {
            throw SenseFailure(code: "incomplete", message: "model.call stopped early (\(cut.rawValue)) after \(reply.count) characters; "
                + "the partial reply is not returned as an answer. Ask for less, or split the request.")
        }
        guard let schema = args["schema"] else { return ToolHost.receipt(.string(reply), effects: effects.rawValue) }
        let value = try JSONValue.parse(Data(reply.utf8))
        try value.validate(schema: schema)
        return ToolHost.receipt(value, effects: effects.rawValue)
        } catch {
            var failure = Parts.fields(ToolHost.failure(Task.isCancelled || error is CancellationError ? CancellationError() : contextualFailure(error,
                operation: "model.call"), effects: effects.rawValue, execution: "attempted"))
            if let reported = OwnedProgramRunner.reportedEffect(failure["effects"]) { effects = effects.merging(reported) }
            failure["effects"] = .string(effects.rawValue)
            return .object(failure)
        }
    }
}
