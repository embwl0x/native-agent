import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `PartThoughtTools.swift` | Part thought shares the originating ToolHost and gate chain; retains uncertain effects; a kept hand no dispatcher has confirmed is drawn afresh |

actor PartThoughtTools: ToolDispatchClient {
    let host: any OwnedProgramHostProfile
    let names: [String]
    let execution: OwnedProgramExecution
    private var inFlight = 0
    private var observed = ToolFailureError.Effects.none

    init(host: any OwnedProgramHostProfile, names: [String], execution: OwnedProgramExecution) {
        self.host = host; self.names = names; self.execution = execution
    }

    var effects: ToolFailureError.Effects {
        inFlight > 0 ? observed.merging(.unknown) : observed
    }

    func preApprovalRefusal(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue], surface: String) async -> JSONValue? {
        return nil
    }

    func listAvailableTools(turn: Turn?, surface: String) async throws -> [String] {
        guard Set(names).isSubset(of: ["app"]) else {
            throw SenseFailure(code: "bad_input", message: "model.call's tools names only app; actions remain the part's declared reach.")
        }
        return names
    }
    func listAvailableToolSchemas(turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        let offered = Set(try await listAvailableTools(turn: turn, surface: surface))
        let schemas = AppToolExecutor.appToolSchemas()
        if offered.contains("app"), let pending = AppToolExecutor.Hand.pending, !AppToolExecutor.Hand.settle(pending, offered: []) {
            return AppToolExecutor.appToolSchemas().filter { offered.contains($0.name) }
        }
        return schemas.filter { offered.contains($0.name) }
    }
    func dispatch(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        try Task.checkCancellation()
        guard names.contains(tool), tool == "app" else {
            throw SenseFailure(code: "undeclared_dependency", message: "The thought asked to call something it was not offered.")
        }
        var input = input
        if !host.scriptKey.isEmpty { input[host.scriptKey] = .bool(true) }
        let args = if case .object(let args)? = input["args"] { args } else { [String: JSONValue]() }
        let read = if let id = input["action"]?.stringValue {
            try host.action(id)?.readOnly(args) == true
        } else { input["page"] != nil || input["find"] != nil }
        inFlight += 1
        let userText = execution.turn?.userText
        var execution = execution
        execution.turn = turn.with(\.userText, userText)
        execution.toolInvocation = invocation
        let receipt = await host.perform(input, execution: execution)
        let fields = if case .object(let fields) = receipt { fields } else { [String: JSONValue]() }
        let effects: ToolFailureError.Effects = OwnedProgramRunner.effects(fields) ?? (read ? .none : .unknown)
        observed = observed.merging(effects)
        inFlight -= 1
        return receipt
    }
}
