import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramHostProfile.swift` | Host vocabulary, admission and execution profile for authored programs |

/// App calls hand their execution's turn to ordinary gates; primitives check declared reach and protected stores on every call. Live senses use
/// source-bound adapters without turn authority; hosts cannot publish versions or expand Trust.
public protocol OwnedProgramHostProfile: Sendable {
    var actionIDs: [String] { get throws }
    func bindingNames() throws -> @Sendable (String) -> [String]
    var allowsNotebook: Bool { get }
    var floorReasons: Set<String> { get }
    var scriptKey: String { get }
    func action(_ id: String) throws -> OwnedProgramAction?
    func canonicalAction(_ id: String) throws -> String
    func doorInput(id: String, given: [JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError>
    func callArgumentsForEvidence(_ id: String, given: [JSONValue]) throws -> [JSONValue]
    func opensHomeItem(_ input: [String: JSONValue]) -> Bool
    func secretLine(_ text: String) -> Bool
    func checkNotebook(_ value: Data?, keyedWrite: Bool) async throws
    func evidence(_ receipt: JSONValue) -> OwnedProgramReceiptEvidence
    func receiptField(_ key: String, in receipt: JSONValue) -> JSONValue?
    func answer(_ receipt: JSONValue) -> JSONValue
    func perform(_ input: [String: JSONValue], execution: OwnedProgramExecution) async -> JSONValue
    func validationPerform(_ input: [String: JSONValue], fixture: OwnedProgramFixtures, execution: OwnedProgramExecution) async -> JSONValue
    func decide(_ question: String, data: JSONValue, execution: OwnedProgramExecution) async throws -> JSONValue?
    func checkPrimitive(_ operation: String, arguments: JSONValue, fixture: OwnedProgramFixtures?, execution: OwnedProgramExecution) async -> JSONValue?
    func primitiveAction(_ operation: String) -> OwnedProgramAction?
    /// Keep partial and unknown effects in terminal receipts; suppress preview effects and propagate preview into nested programs.
    func primitive(_ operation: String, arguments: JSONValue, preview: Bool, execution: OwnedProgramExecution) async throws -> JSONValue
    func reach(_ name: String, execution: OwnedProgramExecution) async throws -> JSONValue
}

extension OwnedProgramHostProfile {
    public func bindingNames() throws -> @Sendable (String) -> [String] {
        let names = try actionIDs
        return { space in space.isEmpty ? names : names.filter { $0 == space || $0.hasPrefix(space + ".") } }
    }

    public var allowsNotebook: Bool { true }
    public func checkNotebook(_ value: Data?, keyedWrite: Bool) async throws {}
    public func answer(_ receipt: JSONValue) -> JSONValue { receipt }
    public func validationPerform(_ input: [String: JSONValue], fixture: OwnedProgramFixtures, execution: OwnedProgramExecution) async -> JSONValue {
        await fixture.reply(input, execution: execution)
    }
    public func decide(_ question: String, data: JSONValue, execution: OwnedProgramExecution) async throws -> JSONValue? { nil }
    public func checkPrimitive(_ operation: String, arguments: JSONValue, fixture: OwnedProgramFixtures?, execution: OwnedProgramExecution) async -> JSONValue? { nil }
    public func primitiveAction(_ operation: String) -> OwnedProgramAction? { nil }
    public func primitive(_ operation: String, arguments: JSONValue, preview: Bool, execution: OwnedProgramExecution) async throws -> JSONValue {
        throw SenseFailure(code: "unsupported", message: "This host does not admit primitive \(operation).")
    }
    public func reach(_ name: String, execution: OwnedProgramExecution) async throws -> JSONValue {
        throw SenseFailure(code: "unsupported", message: "Only the agent's turn part reaches turn.\(name)().")
    }
}
