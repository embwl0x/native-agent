import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramHostProfile.swift` | Host vocabulary, admission and execution profile for authored programs |

package typealias ScriptActionBinding = (id: String, action: OwnedProgramAction?,
    input: @Sendable ([JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError>)

package protocol ScriptActionHost: OwnedProgramHostProfile {
    func bindScriptAction(_ id: String) throws -> ScriptActionBinding
    func actionAnswerForm(_ value: JSONValue, id: String, given: [JSONValue], read: Bool, flatContinuation: JSONValue?) -> OwnedProgramAnswerForm?
}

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
    func shownScript(_ source: String) -> String
    func checkNotebook(_ value: Data?, keyedWrite: Bool) async throws
    func evidence(_ receipt: JSONValue) -> OwnedProgramReceiptEvidence
    func receiptField(_ key: String, in receipt: JSONValue) -> JSONValue?
    func answer(_ receipt: JSONValue, read: Bool) -> JSONValue
    func answerForm(_ value: JSONValue, input: [String: JSONValue], read: Bool, flatContinuation: JSONValue?) -> OwnedProgramAnswerForm?
    func perform(_ input: [String: JSONValue], execution: OwnedProgramExecution) async -> JSONValue
    func validationPerform(_ input: [String: JSONValue], fixture: OwnedProgramFixtures, execution: OwnedProgramExecution) async -> JSONValue
    func decide(_ question: String, data: JSONValue, execution: OwnedProgramExecution) async throws -> JSONValue?
    func checkPrimitive(_ operation: String, arguments: JSONValue, fixture: OwnedProgramFixtures?, execution: OwnedProgramExecution) async -> JSONValue?
    func primitiveAction(_ operation: String) -> OwnedProgramAction?
    func primitive(_ operation: String, arguments: JSONValue, preview: Bool, execution: OwnedProgramExecution) async throws -> JSONValue
    func reach(_ name: String, execution: OwnedProgramExecution) async throws -> JSONValue
}

public struct OwnedProgramAnswerForm: Sendable {
    public enum Coverage: Sendable {
        case complete
        case partial(String)
        case unknown
    }

    package let covers: String?
    package var valueInResult = false
    private let coverage: Coverage
    package let continuation: (action: String, args: [String: JSONValue])?

    public init(covers: String?, coverage: Coverage, continuation: (action: String, args: [String: JSONValue])? = nil) {
        self.covers = covers
        self.coverage = coverage
        self.continuation = continuation
    }

    package var frame: JSONValue {
        let complete: JSONValue, why: JSONValue
        switch coverage {
        case .complete: (complete, why) = (.bool(true), .null)
        case .partial(let reason): (complete, why) = (.bool(false), .string(reason))
        case .unknown: (complete, why) = (.null, .string("The owner does not say whether this is whole."))
        }
        return .object(["covers": covers.map(JSONValue.string) ?? .null, "complete": complete, "why": why,
                        "next": continuation.map { .object($0.args) } ?? .null])
    }
}

extension OwnedProgramHostProfile {
    public func bindingNames() throws -> @Sendable (String) -> [String] {
        let names = try actionIDs
        return { space in space.isEmpty ? names : names.filter { $0 == space || $0.hasPrefix(space + ".") } }
    }

    public var allowsNotebook: Bool { true }
    public func checkNotebook(_ value: Data?, keyedWrite: Bool) async throws {}
    public func answer(_ receipt: JSONValue, read: Bool) -> JSONValue { receipt }
    public func answerForm(_ value: JSONValue, input: [String: JSONValue], read: Bool, flatContinuation: JSONValue?) -> OwnedProgramAnswerForm? { nil }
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
