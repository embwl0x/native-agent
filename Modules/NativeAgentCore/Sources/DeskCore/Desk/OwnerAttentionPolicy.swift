import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `OwnerAttentionPolicy.swift` | One owner-attention policy from approvals, Desk waits and inbox choices |


/// Every surface shares canonical consent, owner-wait and inbox-choice evidence.
/// Generic blockage never proves the user must act; memory review belongs to the agent.
public enum OwnerAttentionPolicy {
    private static let genericOwnerNames: Set<String> = ["owner", "user", "human"]

    public static func approvalWaits(status: String, agentOwned: Bool) -> Bool {
        !agentOwned && status.lowercased() == "pending"
    }

    public static func canonicalWaitingOn(_ raw: String, dataRoot: URL) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return matchesOwner(trimmed, dataRoot: dataRoot) == true ? "owner" : trimmed
    }

    public static func waitsOnOwner(_ item: DeskItem) -> Bool {
        waitsOnOwner(item, dataRoot: PersistenceCore.defaultDataRoot()) == true
    }

    public static func waitsOnOwner(_ item: DeskItem, dataRoot: URL) -> Bool? {
        guard !item.status.isTerminal, let waitingOn = item.waitingOn else { return false }
        return matchesOwner(waitingOn, dataRoot: dataRoot, inText: true)
    }

    private static func matchesOwner(_ waitingOn: String, dataRoot: URL, inText: Bool = false) -> Bool? {
        let party = waitingOn.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !party.isEmpty else { return false }
        if genericOwnerNames.contains(party) { return true }
        guard let names = OwnerName.shared.names(dataRoot: dataRoot), !names.isEmpty else { return nil }
        return names.contains(party) || (inText && names.contains { name in
            party.range(of: "\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b", options: .regularExpression) != nil
        })
    }

    /// Unresolved cards need a real choice beyond reading or filing; informational notices do not wait on the user.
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
            let full = (profile["userName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let names: Set<String> = full.split(whereSeparator: \.isWhitespace).first.map { [full, String($0)] } ?? []
            roots[root] = (stamp, names)
            return names
        }
    }
}
