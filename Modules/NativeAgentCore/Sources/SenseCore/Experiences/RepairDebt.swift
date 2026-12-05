import Foundation
import NativeAgentCore
// Blueprint: | `RepairDebt.swift` | `RepairDebt`: typed repair owed by an experience, with one codec to persisted claim lines |

/// The repair one experience owes. Its persisted form is the experience's claim
/// lines (`owner: …`, `operation: …`, `lever: …`, `next_call: …`, `tap: …`),
/// read and written only here; each value is kept verbatim, never split.
public struct RepairDebt: Sendable, Equatable {
    public var owner: String?
    public var operation: String?
    public var lever: String?
    public var nextCall: String?
    public var tap: String?

    public init(owner: String?, operation: String?, lever: String? = nil, nextCall: String? = nil, tap: String? = nil) {
        self.owner = owner
        self.operation = operation
        self.lever = lever
        self.nextCall = nextCall
        self.tap = tap
    }

    public init(_ experience: Experience) { self.init(claims: experience.claims) }

    public init(claims: [Experience.Claim]) {
        func line(_ key: String) -> String? {
            claims.first { $0.claim.hasPrefix(key + ": ") }.map { String($0.claim.dropFirst(key.count + 2)) }
        }
        self.init(owner: line("owner"), operation: line("operation"), lever: line("lever"),
                  nextCall: line("next_call"), tap: line("tap"))
    }

    public var claims: [Experience.Claim] {
        [("owner", owner), ("operation", operation), ("lever", lever), ("next_call", nextCall), ("tap", tap)]
            .compactMap { key, value in value.map { Experience.Claim(claim: key + ": " + $0, evidence: []) } }
    }

    public func matches(operation: String, owner: String) -> Bool { self.operation == operation && self.owner == owner }

    public func isSettled(by operation: String) -> Bool {
        self.operation == operation || lever == operation
            || self.operation.map { !$0.contains(":") && operation.hasPrefix($0 + ":") } == true
    }

    /// The claim lines a debt `isSettled(by: operation)` carries: its operation, its lever, or the bare action name.
    static func settlingLines(_ operation: String) -> [String] {
        ["operation: " + operation, "lever: " + operation]
            + (operation.firstIndex(of: ":").map { ["operation: " + String(operation[..<$0])] } ?? [])
    }
}
