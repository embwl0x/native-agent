import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramFixtures.swift` | Intercepts rehearsal calls by exact tape match and records fixture completion |

/// Captured replies are fixtures and must never admit live effects.
public actor OwnedProgramFixtures: OwnedProgramHostProfile {
    nonisolated let notebookID = UUID().uuidString
    private nonisolated let base: any OwnedProgramHostProfile
    private let calls: [JSONValue]?
    private let decisions: Bool
    public private(set) var recorded: [JSONValue] = []
    private var next = 0
    private var faulted = false
    public init(base: any OwnedProgramHostProfile, calls: [JSONValue]?, decisions: Bool = false) {
        self.base = base; self.calls = calls; self.decisions = decisions
    }
    public var finished: Bool { !faulted && (calls == nil || next == calls?.count) }
    public var captured: Bool { decisions }
    public nonisolated var actionIDs: [String] { get throws { try base.actionIDs } }
    public nonisolated var allowsNotebook: Bool { base.allowsNotebook }
    public nonisolated var floorReasons: Set<String> { base.floorReasons }
    public nonisolated var scriptKey: String { base.scriptKey }
    public nonisolated func action(_ id: String) throws -> OwnedProgramAction? { try base.action(id) }
    public nonisolated func canonicalAction(_ id: String) throws -> String { try base.canonicalAction(id) }
    public nonisolated func doorInput(id: String, given: [JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError> {
        base.doorInput(id: id, given: given)
    }
    public nonisolated func opensHomeItem(_ input: [String: JSONValue]) -> Bool { base.opensHomeItem(input) }
    public nonisolated func callArgumentsForEvidence(_ id: String, given: [JSONValue]) throws -> [JSONValue] {
        try base.callArgumentsForEvidence(id, given: given)
    }
    public nonisolated func secretLine(_ text: String) -> Bool { base.secretLine(text) }
    public nonisolated func checkNotebook(_ value: Data?, keyedWrite: Bool) async throws {
        try await base.checkNotebook(value, keyedWrite: keyedWrite)
    }
    public nonisolated func evidence(_ receipt: JSONValue) -> OwnedProgramReceiptEvidence { base.evidence(receipt) }
    public nonisolated func receiptField(_ key: String, in receipt: JSONValue) -> JSONValue? { base.receiptField(key, in: receipt) }
    public nonisolated func answer(_ receipt: JSONValue) -> JSONValue { base.answer(receipt) }
    public nonisolated func primitiveAction(_ operation: String) -> OwnedProgramAction? { base.primitiveAction(operation) }

    public func perform(_ input: [String: JSONValue], execution: OwnedProgramExecution) async -> JSONValue {
        await base.validationPerform(input, fixture: self, execution: execution)
    }

    /// Recording may read through the door but must intercept effects; replay answers all calls from sealed capture.
    public func reply(_ input: [String: JSONValue], execution: OwnedProgramExecution) async -> JSONValue {
        let id = input["action"]?.stringValue
        let operation = id.map { "app." + $0 } ?? (input["find"] == nil ? "read" : "find")
        let args = id == nil
            ? JSONValue.object(input.filter { !$0.key.hasPrefix("__") && !OwnedProgram.Calls.optionKeys.contains($0.key) })
            : input["args"] ?? .object([:])
        let options = JSONValue.object(input.filter { OwnedProgram.Calls.optionKeys.contains($0.key) })
        do {
            if calls != nil { return try consume(operation, arguments: args, options: options) }
            let result = try reads(input) ? await base.perform(input, execution: execution) : Self.placeholder(operation)
            record(operation, arguments: args, result: result, options: options)
            return result
        } catch {
            return .object(["status": .string("failed"), "reason": .string("fixture_mismatch"),
                            "detail": .string(error.localizedDescription), "effects": .string("none")])
        }
    }

    public func primitive(_ operation: String, arguments: JSONValue, preview: Bool, execution: OwnedProgramExecution) async throws -> JSONValue {
        if let refused = await base.checkPrimitive(operation, arguments: arguments, fixture: self, execution: execution) { return refused }
        let result: JSONValue
        if calls != nil {
            let call = try consumeCall(operation, arguments: arguments)
            if let receipt = call["receipt"] { return receipt }
            result = call["result"] ?? .null
        }
        else {
            result = Self.placeholder(operation).objectValue?["result"] ?? .null
            record(operation, arguments: arguments, result: result)
        }
        return .object(["status": .string("ok"), "effects": .string("none"), "result": result,
                        "captured": .bool(result.objectValue?["captured"] == .bool(true))])
    }

    public func ownsStream(_ id: String, opening: String, reading: String, closing: String) -> Bool {
        guard let calls else { return false }
        for value in calls.prefix(next).reversed() {
            guard let call = value.objectValue, let operation = call["operation"]?.stringValue else { continue }
            let receipt = call["receipt"]
            guard receipt == nil || receipt?.objectValue?["status"] == .string("ok"),
                  let result = (receipt?.objectValue?["result"] ?? call["result"])?.objectValue else { continue }
            switch operation {
            case opening where result["id"] == .string(id):
                return true
            case closing, reading:
                guard call["args"]?.objectValue?["id"] == .string(id) else { continue }
                if result["closed"] == .bool(true) || result["done"] == .bool(true) { return false }
            default: break
            }
        }
        return false
    }

    public func decide(_ question: String, data: JSONValue, execution: OwnedProgramExecution) throws -> JSONValue? {
        guard decisions else { return nil }
        let args: JSONValue = .object(["question": .string(question), "data": data])
        if calls != nil { return try consume("app.decide", arguments: args) }
        let answer: JSONValue = .object(["captured": .bool(true), "operation": .string("app.decide"), "answer": .null])
        record("app.decide", arguments: args, result: answer)
        return answer
    }

    private func record(_ operation: String, arguments: JSONValue, result: JSONValue, options: JSONValue = .object([:])) {
        recorded.append(.object(["operation": .string(operation), "args": arguments, "options": options, "result": result]))
    }

    /// Only the candidate may run during recording; nested authored programs can have effects and cannot count as reads.
    private nonisolated func reads(_ input: [String: JSONValue]) throws -> Bool {
        guard let id = input["action"]?.stringValue else { return true }
        guard let action = try base.action(id), !action.program else { return false }
        return action.readOnly(input["args"]?.objectValue ?? [:])
    }

    public static func placeholder(_ operation: String) -> JSONValue {
        let result: [String: JSONValue] = ["captured": .bool(true), "operation": .string(operation)]
        return .object(["status": .string("ok"), "effects": .string("none"), "captured": .bool(true), "result": .object(result)])
    }

    public static func summary(_ fixtures: JSONValue) -> String {
        let calls = fixtures.arrayValue?.flatMap { $0.objectValue?["calls"]?.arrayValue ?? [] } ?? []
        let intercepted = calls.filter {
            let result = $0.objectValue?["result"]?.objectValue ?? [:]
            return result["captured"] == .bool(true) || result["result"]?.objectValue?["captured"] == .bool(true)
        }
        return """
            Rehearsed supplied input: \(calls.count - intercepted.count) data reads; \(intercepted.count) intercepted. Intercepted replies are not \
            behavioral evidence; no other input or branch is proven.
            """
    }

    private func consume(_ operation: String, arguments: JSONValue, options: JSONValue = .object([:])) throws -> JSONValue {
        try consumeCall(operation, arguments: arguments, options: options)["result"] ?? .null
    }

    private func consumeCall(_ operation: String, arguments: JSONValue, options: JSONValue = .object([:])) throws -> [String: JSONValue] {
        guard let calls, calls.indices.contains(next), case .object(let call) = calls[next],
              call["operation"] == .string(operation), call["args"] == arguments, call["result"] != nil else {
            faulted = true
            throw SenseFailure(code: "fixture_mismatch", message: "Declare the exact intercepted call and result for \(operation). No effect ran.")
        }
        guard (call["options"] ?? .object([:])) == options else {
            faulted = true
            throw SenseFailure(code: "fixture_mismatch", message: "The operational options for \(operation) differ from its recorded call. No effect ran.")
        }
        next += 1
        return call
    }
}
