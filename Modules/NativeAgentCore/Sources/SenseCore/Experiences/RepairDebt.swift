import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `RepairDebt.swift` | Repair debt claim codec, shared readout and next-call decoding |

public struct RepairDebt: Sendable, Equatable {
    public var owner: String?
    public var operation: String?
    public var lever: String?
    public var nextCall: String?
    public var tap: String?
    private(set) var failed: FailedOperation?
    private var recordedRun = false

    var requiresRun: Bool {
        if recordedRun { return true }
        guard let operation else { return false }
        if owner?.hasPrefix("ability ") == true, !operation.hasPrefix("ability."), let nextCall,
           Self.readCall(nextCall).value?.objectValue?["input"]?.objectValue?["action"] == .string("ability.read") { return true }
        return operation.hasPrefix("part.") && AbilityStore.isAbilityID(String(operation.dropFirst(5)))
            || operation.hasPrefix("authored.") || operation == "ability.resume" || owner == "authored." + operation
    }

    public init(owner: String?, operation: String?, lever: String? = nil, nextCall: String? = nil, tap: String? = nil, run: AbilityRun? = nil) {
        self.owner = owner
        self.operation = operation
        self.lever = lever
        self.nextCall = nextCall
        self.tap = tap
        self.failed = run.map(FailedOperation.init)
        self.recordedRun = run != nil
    }

    public init(_ experience: Experience) { self.init(claims: experience.claims) }

    public init(claims: [Experience.Claim]) {
        func line(_ key: String) -> String? {
            claims.first { $0.claim.hasPrefix(key + ": ") }.map { String($0.claim.dropFirst(key.count + 2)) }
        }
        self.init(owner: line("owner"), operation: line("operation"), lever: line("lever"),
                  nextCall: line("next_call"), tap: line("tap"))
        if let value = line("ability operation") {
            recordedRun = true
            failed = try? JSONDecoder().decode(FailedOperation.self, from: Data(value.utf8))
        }
    }

    public var claims: [Experience.Claim] {
        [("owner", owner), ("operation", operation), ("lever", lever), ("next_call", nextCall), ("tap", tap),
         ("ability operation", failed?.encoded)]
            .compactMap { key, value in value.map { Experience.Claim(claim: key + ": " + $0, evidence: []) } }
    }

    package typealias Call = (value: JSONValue?, words: String, recorded: String?)

    package struct Readout {
        package let title: String, words: String
        package let owner: String?, tap: String?, state: String?
        fileprivate let callClaim: String?
        package var nextCall: Call? { callClaim.map(RepairDebt.readCall) }
    }

    package func readout(_ experience: Experience) -> Readout {
        let operation = self.operation ?? experience.outcome?.domain
        let state = experience.owes["repair"]?.phase.rawValue
        let named = [operation, state, owner.map { "(" + $0 + ")" }].compactMap { $0 }.joined(separator: " ")
        var words = experience.face?.words ?? (named.isEmpty ? experience.id : named)
        if let failed, failed.count > 0 { words += " " + failed.words }
        if let comparison = experience.claims.last(where: { $0.claim.hasPrefix(Self.comparison) }) {
            words += " " + String(comparison.claim.dropFirst(Self.comparison.count))
        } else if requiresRun && (failed?.count ?? 0) == 0 {
            words += " " + FailedOperation.unknown
        }
        return Readout(title: Self.title(operation), words: words,
                       owner: owner, tap: tap, state: state, callClaim: nextCall)
    }

    private static func title(_ operation: String?) -> String {
        guard let operation, let head = operation.split(separator: ":").first else { return "A repair with no recorded operation" }
        func words(_ part: Substring) -> String { part.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ") }
        func wordShaped(_ part: Substring) -> Bool { part.count <= 40 && !part.contains(where: { $0.isNumber || $0 == "/" }) }
        let parts = Array(operation.split(separator: ":").dropFirst())
        let subject = parts.indices.filter { index in
            wordShaped(parts[index]) && !(index + 1 < parts.count && !wordShaped(parts[index + 1]))
        }.map { words(parts[$0]) }
        let named = words(head)
        let title = named.prefix(1).uppercased() + named.dropFirst()
        return subject.isEmpty ? title : title + ": " + subject.joined(separator: ", ")
    }

    package static func readCall(_ call: String) -> Call {
        do {
            let doorCall = call.hasPrefix("app ")
            let parsed = try JSONValue.parse(Data((doorCall ? call.dropFirst(4) : call[...]).utf8))
            let value: JSONValue = doorCall ? .object(["tool": .string("app"), "input": parsed]) : parsed
            guard let fields = value.objectValue, let tool = fields["tool"]?.nonblankString, let input = fields["input"]?.objectValue else {
                return (nil, "Repair call unreadable: expected a tool name and object input in the next_call claim.", nil)
            }
            let verb = input["action"]?.nonblankString ?? input["page"]?.nonblankString ?? input["find"]?.nonblankString ?? tool
            return (value, "repair with " + verb, call)
        } catch {
            return (nil, "Repair call unreadable: " + error.localizedDescription, nil)
        }
    }

    public func matches(operation: String, owner: String) -> Bool { self.operation == operation && self.owner == owner }

    public func isSettled(by operation: String) -> Bool {
        recovery(by: operation, run: nil).accepted
    }

    func concerns(_ operation: String) -> Bool {
        self.operation == operation || lever == operation
            || self.operation.map { !$0.contains(":") && operation.hasPrefix($0 + ":") } == true
    }

    static func settlingLines(_ operation: String) -> [String] {
        ["operation: " + operation, "lever: " + operation]
            + (operation.firstIndex(of: ":").map { ["operation: " + String(operation[..<$0])] } ?? [])
    }
}
