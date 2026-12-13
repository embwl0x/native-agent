import Synchronization
import Foundation
import NativeAgentShared

// Blueprint: | `CapabilityLifecycle.swift` | `CapabilityLifecycle`: shared lifecycle and keep authority |

public enum CapabilityLifecycle {
    public enum Action: Sendable { case change, enable, restore, drop }

    public enum Store: String, CaseIterable, Sendable {
        case skills, tools, senses

        public func directory(in root: URL) -> URL { root.appendingPathComponent(rawValue, isDirectory: true) }
    }
    public static let protectedStores = Store.allCases.map(\.rawValue) + ["abilities", "trust", "security", "catalog", "persona", "workflows/approvals",
                                                                       "paired_phones.json", "telegram", "slack"]

    public static var turnWriteCheck: @Sendable (Turn?) -> (@Sendable () -> ToolFailureError?) {
        get { authority.withLock { $0.provenance } }
        set { authority.withLock { $0.provenance = newValue } }
    }

    public static var ownerTrusts: @Sendable (URL, String) -> Bool {
        get { authority.withLock { $0.peerTrust } }
        set { authority.withLock { $0.peerTrust = newValue } }
    }

    public static var keepAuthority: @Sendable (URL) -> Bool {
        get { authority.withLock { $0.keepTrust } }
        set { authority.withLock { $0.keepTrust = newValue } }
    }
    private struct Authority {
        var provenance: @Sendable (Turn?) -> (@Sendable () -> ToolFailureError?) = { turn in
            { turn == nil ? nil : ToolFailureError("Trust is not bound yet, so this turn cannot change senses, abilities or skills. Try again once the app has started.",
                effects: .none, owner: "trust", code: "trust_unbound", status: .refused) }
        }
        var peerTrust: @Sendable (URL, String) -> Bool = { _, _ in false }
        var keepTrust: @Sendable (URL) -> Bool = { _ in false }
    }
    private static let authority = Mutex(Authority())

    public static func peerRefusal(_ who: String, tap: String?) -> ToolFailureError {
        ToolFailureError("\(who) is an untrusted source, so it cannot change senses, abilities or skills on this run. "
            + (tap.map { "The user can trust this source at \($0) to authorize future runs." }
               ?? """
                   The saved steer has no authenticated contact binding. It cannot be elevated by renaming it; obtain a new request through an authenticated \
                   connected agent, or let the work go.
                   """),
            effects: .none, owner: "peer \(who) (not elevated)", tap: tap, personDecides: true)
    }

    public static func requireWrite(turn: Turn?) throws {
        if let refusal = turnWriteCheck(turn)() { throw refusal }
    }

    public static func requireKeep(ownerAuthorized: Bool) throws {
        guard ownerAuthorized else {
            throw NSError(domain: "CapabilityLifecycle", code: 403, userInfo: [NSLocalizedDescriptionKey:
                "Below Full Mac, keeping an ability is the owner's"])
        }
    }

    public static let offActors: Set<String> = ["owner", "hers", "peer", "agent"]

    public static func requiresOwnerToEnable(isOff: Bool, disabledBy: String?) -> Bool {
        !["hers", "peer", "agent"].contains(disabledBy ?? "") && (isOff || disabledBy != nil)
    }

    public static func nextVersion(_ versions: [Int], requested: Int = 1) throws -> Int {
        let newest = versions.max() ?? 0
        guard newest < Int.max else {
            throw NSError(domain: "CapabilityLifecycle", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Capability version overflow."])
        }
        return max(newest + 1, requested)
    }

    public static let worldStops: Set<String> = ["state_changed", "stale_version"]

    public static func repeatedStop(_ runs: [String]) -> String? {
        let last = runs.suffix(3).filter { worldStops.contains(String($0.split(separator: "@").first ?? "")) }
        return Dictionary(grouping: last, by: { $0 }).first { $0.value.count >= 2 }?.key
    }

    public static let inputLimit = 10
}
