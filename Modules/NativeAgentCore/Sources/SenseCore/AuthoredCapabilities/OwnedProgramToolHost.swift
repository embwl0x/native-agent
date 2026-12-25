import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramToolHost.swift` | Tool host admission, execution and nested thought port |

public protocol OwnedProgramToolHost: OwnedProgramHostProfile {
    func admitModel(turn: Turn?) async throws -> Turn
    func callAdvice(_ id: String, given: [OwnedProgram.Calls.Argument]?) async throws -> JSONValue
    func dependencyRevision() throws -> [String]
    func viewed() -> any OwnedProgramToolHost
    func performReach(_ operation: String, arguments: JSONValue, execution: OwnedProgramExecution) async throws -> JSONValue
    func dependencyShape(_ id: String) throws -> JSONValue?
    func callProblem(_ id: String, given: [OwnedProgram.Calls.Argument], schema: JSONValue?) throws -> String?
    func admitTool(_ id: String, input: [String: JSONValue], execution: OwnedProgramExecution,
        effect: (@Sendable () async throws -> JSONValue)?) async -> JSONValue?
    func recordRefusal(_ result: JSONValue, input: [String: JSONValue], turn: Turn, surface: String) async -> JSONValue
    func picture(_ id: String, execution: OwnedProgramExecution) throws -> LLMContentBlock
    func think(messages: [LLMMessage], tools: [String], surface: String?, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution,
        purpose: String) async -> OwnedProgramThought
}

public extension OwnedProgramToolHost {
    func viewed() -> any OwnedProgramToolHost { self }
    func callProblem(_ id: String, given: [OwnedProgram.Calls.Argument]) throws -> String? {
        try callProblem(id, given: given, schema: nil)
    }
    func callAdvice(_ id: String, given: [OwnedProgram.Calls.Argument]?) async throws -> JSONValue {
        throw SenseFailure(code: "unavailable", message: "This host has no app-action correction for \(id).")
    }
    func picture(_ id: String, execution: OwnedProgramExecution) throws -> LLMContentBlock {
        throw SenseFailure(code: "unavailable", message: "This host holds no pictures.")
    }
    func think(messages: [LLMMessage], tools: [String], surface: String?, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution,
        purpose: String) async -> OwnedProgramThought {
        .init(output: .failure(SenseFailure(code: "unavailable", message: "This host has no canonical owner for a thought that calls app.")), effects: .none)
    }
}
