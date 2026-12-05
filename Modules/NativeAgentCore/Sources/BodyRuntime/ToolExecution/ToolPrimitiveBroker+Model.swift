import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `ToolPrimitiveBroker+Model.swift` | Nested model calls and their effects |

extension ToolPrimitiveBroker {
    func model(_ args: [String: JSONValue], host: any OwnedProgramToolHost, profile: (any OwnedProgramHostProfile)?,
        execution: OwnedProgramExecution) async throws -> JSONValue {
        var effects = "none"
        do {
        let purpose = try text(args, "purpose").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !purpose.isEmpty else { throw Self.inputFailure("missing_model_purpose", field: "purpose",
            accepted: "a nonempty string describing why this model call is needed") }
        // Tool thinking admits its requested surface through the canonical owner. It must not require an unrelated Chat pick first.
        if args["tools"] == nil, args["surface"] == nil,
           execution.turn?.client == nil || execution.turn?.admission == nil {
            var admitted = execution
            admitted.turn = try await host.admitModel(turn: execution.turn)
            guard admitted.turn?.client != nil, admitted.turn?.admission != nil else {
                throw SenseFailure(code: "unavailable", message: "The part host did not admit a model and client for model.call.")
            }
            return try await self.model(args, host: host, profile: profile, execution: admitted)
        }
        var messages: [LLMMessage]
        if args["prompt"] != nil, args["messages"] == nil { messages = [.user(try text(args, "prompt"))] }
        else if args["prompt"] == nil, case .array(let rows)? = args["messages"], !rows.isEmpty {
            messages = try rows.map { row in
                let fields = Parts.fields(row)
                guard let role = LLMMessage.Role(rawValue: try text(fields, "role")) else {
                    throw Self.inputFailure("invalid_model_message", field: "messages", accepted: "[{role: user|assistant|system, content: string}]")
                }
                return LLMMessage(role: role, content: [.text(try text(fields, "content"))])
            }
        } else { throw Self.inputFailure("invalid_model_input", field: "prompt/messages",
            accepted: "a string prompt or a nonempty messages array, exclusively") }
        if let schema = args["schema"] {
            messages.append(.user(try completionPolicy("authored-thought", arguments: [
                String(decoding: try schema.serializedData(pretty: false), as: UTF8.self)])))
        }
        let signal = Parts.fields(execution.input ?? .null)["signal"]
        let suffix = if case .string(let signal)? = signal { [signal] } else { [String]() }
        let auditPurpose = (["ability", abilityID, purpose] + suffix).joined(separator: ":")
        let toolNames = try Parts.declaredStrings(args["tools"], name: "model.call tools")
        let surface = args["surface"]?.stringValue
        if args["surface"] != nil, surface?.isEmpty != false {
            throw Self.inputFailure("invalid_model_surface", field: "surface", accepted: "a nonempty existing model-routing surface")
        }
        if let surface, !MODEL_SURFACES.contains(canonicalRoutingSurface(surface)) {
            throw Self.inputFailure("unknown_model_surface", field: "surface", accepted: MODEL_SURFACES.sorted().joined(separator: ", "))
        }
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
            guard let client = execution.turn?.client, let model = execution.turn?.admission?.model else {
                throw SenseFailure(code: "unavailable", message: "model.call needs the part run's admitted model.")
            }
            var call = LLMCall(turn: execution.turn, surface: execution.surface, purpose: auditPurpose)
            call.preview = execution.preview
            return try await { () async throws -> (String, LLMToolBoundaryReason?) in
                var reply = ""
                var cut: LLMToolBoundaryReason?
                for try await event in client.streamMessages(messages: messages, system: purpose, model: model,
                    tools: nil, call: call) {
                    switch event {
                    case .textDelta(let text): reply += text
                    case .toolBoundary(let reason): cut = cut ?? reason
                    default: break
                    }
                }
                return (reply, cut)
            }()
        }()
        if let cut {
            throw SenseFailure(code: "incomplete", message: "model.call stopped early (\(cut.rawValue)) after \(reply.count) characters; "
                + "the partial reply is not returned as an answer. Ask for less, or split the request.")
        }
        guard let schema = args["schema"] else { return ToolHost.receipt(.string(reply), effects: effects) }
        let value = try JSONValue.parse(Data(reply.utf8))
        try value.validate(schema: schema)
        return ToolHost.receipt(value, effects: effects)
        } catch {
            var failure = Parts.fields(ToolHost.failure(Task.isCancelled || error is CancellationError ? CancellationError() : contextualFailure(error,
                operation: "model.call"), effects: effects, execution: "attempted"))
            // A typed error describes its own effects; the thought also owns everything its nested tools already did or left unconfirmed.
            let reported = failure["effects"]
            failure["effects"] = .string(["unknown", "partial", "occurred"].first {
                effects == $0 || reported == .string($0)
            } ?? "none")
            return .object(failure)
        }
    }
}
