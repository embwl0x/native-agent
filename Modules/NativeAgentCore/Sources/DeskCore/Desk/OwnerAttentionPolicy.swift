import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `OwnerAttentionPolicy.swift` | One owner-attention policy from approvals, Desk waits and inbox choices |


public enum OwnerAttentionPolicy {
    private static let genericOwnerNames: Set<String> = ["owner", "user", "human"]
    fileprivate static let earlierNamesKey = "earlierUserNames"

    static func preserveWaitingName(in profile: inout [String: Any]) {
        guard let name = profile["userName"] as? String, !name.isEmpty else { return }
        var earlier = profile[earlierNamesKey] as? [String] ?? []
        if !earlier.contains(name) { earlier.append(name) }
        profile[earlierNamesKey] = earlier
    }

    public static func approvalWaits(status: String, agentOwned: Bool) -> Bool {
        !agentOwned && status.lowercased() == "pending"
    }

    public static func canonicalWaitingOn(_ raw: String, dataRoot: URL) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return matchesOwner(trimmed, dataRoot: dataRoot) == true ? "owner" : trimmed
    }

    public static func leadsWithOwnerName(_ waitingOn: String, dataRoot: URL) -> Bool {
        let party = waitingOn.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard matchesOwner(party, dataRoot: dataRoot) != true, let names = OwnerName.shared.names(dataRoot: dataRoot) else { return false }
        return names.contains { name in
            party.range(of: "^" + NSRegularExpression.escapedPattern(for: name) + "\\b", options: .regularExpression) != nil
        }
    }

    public static func waitsOnOwner(_ item: DeskItem) -> Bool {
        waitsOnOwner(item, dataRoot: PersistenceCore.defaultDataRoot()) == true
    }

    public static func waitsOnOwner(_ item: DeskItem, dataRoot: URL) -> Bool? {
        switch DeskNextMove.party(item, dataRoot: dataRoot) {
        case .owner?: true
        case .other(_, confirmed: false)?: nil
        default: false
        }
    }

    static func matchesOwner(_ waitingOn: String, dataRoot: URL) -> Bool? {
        let party = waitingOn.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !party.isEmpty else { return false }
        if genericOwnerNames.contains(party) { return true }
        guard let names = OwnerName.shared.names(dataRoot: dataRoot), !names.isEmpty else { return nil }
        return names.contains(party)
    }

    public static func inboxAsks(pending: Bool, systemLane: Bool, severity: String, linkedApproval: Bool,
                                 actionIDs: [String]) -> Bool {
        guard pending, !systemLane, severity.lowercased() != "info" else { return false }
        return linkedApproval
            || actionIDs.contains { !["view", "read", "archive", "dismiss"].contains($0.lowercased()) }
    }
}

private final class OwnerName: Sendable {
    static let shared = OwnerName()
    private let cached = Mutex<[URL: (stamp: Date, names: Set<String>)]>([:])

    func names(dataRoot: URL) -> Set<String>? {
        let root = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent("memory/profile.json")
        return cached.withLock { roots in
            guard let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            if let held = roots[root], held.stamp == stamp { return held.names }
            guard let data = try? Data(contentsOf: url),
                  let profile = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let held = [profile["userName"] as? String ?? ""] + (profile[OwnerAttentionPolicy.earlierNamesKey] as? [String] ?? [])
            var names: Set<String> = []
            for name in held {
                let full = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let first = full.split(whereSeparator: \.isWhitespace).first { names.formUnion([full, String(first)]) }
            }
            roots[root] = (stamp, names)
            return names
        }
    }
}
