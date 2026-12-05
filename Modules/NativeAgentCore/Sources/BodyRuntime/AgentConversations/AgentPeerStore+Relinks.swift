import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `AgentPeerStore+Relinks.swift` | Ordered contact identity relinking and retired conversation links. |

extension AgentPeerStore {
    func renameRelinked(from previous: [AgentPeerContact], to peers: [AgentPeerContact], retired held: [String: [RetiredLink]]) {
        let now = Set(peers.map(\.id)), before = Set(previous.map(\.id))
        let file = fileURL.deletingLastPathComponent().appendingPathComponent("retired-links.json")
        var retired = held
        for old in previous where !now.contains(old.id) {
            let links = retired[Self.linkKey(old), default: []]
            if !links.contains(where: { $0.id == old.id }) {
                retired[Self.linkKey(old)] = links + [RetiredLink(id: old.id, allowElevation: old.allowElevation, readsDesk: old.readsDesk)]
            }
        }
        // An id still saved is no retired link, wherever it was retired from (a contact moved to a new route keeps its id).
        retired = retired.mapValues { $0.filter { !now.contains($0.id) } }.filter { !$0.value.isEmpty }
        var renames: [(from: String, to: String)] = []
        let added = peers.filter { !before.contains($0.id) }
        for new in added {
            let key = Self.linkKey(new)
            // Two new contacts on one link name no one agent: its retired ids wait.
            guard let ids = retired[key], added.count(where: { Self.linkKey($0) == key }) == 1 else { continue }
            renames += ids.map(\.id).filter { $0 != new.id }.map { ("peer:" + $0, "peer:" + new.id) }
        }
        if retired != held {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try SwiftNativePersistenceCore.writeDataAtomicDurable(try encoder.encode(retired), to: file)
            } catch { nativeLog("Contacts: retired links could not be kept (%@)", error.localizedDescription) }
        }
        guard !renames.isEmpty else { return }
        let dataRoot = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        // A root with no memory store has no roots to rename; opening one would create it.
        guard SwiftNativeMemoryV2.usesDefaultDataRoot(dataRoot)
            || FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("memory/memory.sqlite").path) else { return }
        let pending = renames
        // Renames run in the order the saves landed (A then B then C), and a retired id clears only once its rename has landed; one that
        // fails stays retired for a later relink on its link.
        Self.renames.withLock { last in
            let previous = last
            last = Task {
                await previous?.value
                for rename in pending {
                    do {
                        _ = try await SwiftNativeMemoryV2.resolvedStorage(dataRoot: dataRoot).renamePrincipal(rename.from, to: rename.to)
                    } catch {
                        nativeLog("Contacts: memories naming %@ still name it, not %@ (%@)", rename.from, rename.to, error.localizedDescription)
                        continue
                    }
                    let operation = "agent.contact.retired-cleanup:" + rename.from
                    do {
                        try Self.clearRetired(String(rename.from.dropFirst("peer:".count)), file: file)
                        await RepairOwed.settle(dataRoot, operation: operation,
                            evidence: .init(source: file.path, id: rename.from)).value
                    } catch {
                        await RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .act,
                            operation: operation, owner: file.path,
                            words: "Memory rename from \(rename.from) to \(rename.to) succeeded. "
                                + "Retired-link cleanup at \(file.path) remains: \(error.localizedDescription)",
                            lever: "Repair the named retired-link dictionary, then remove only the retired ID whose memory rename succeeded; "
                                + "do not repeat the rename.").value
                    }
                }
            }
        }
    }

    private static let renames = Mutex<Task<Void, Never>?>(nil)

    /// One link: an endpoint and, for an ACP host, the folder it starts in, so two workspaces of one host are two links.
    static func linkKey(_ contact: AgentPeerContact) -> String {
        contact.endpoint.absoluteString + (contact.acpWorkingDirectory.map { "|" + $0 } ?? "")
    }

    struct RetiredLink: Codable, Equatable {
        let id: String
        let allowElevation: Bool?
        let readsDesk: Bool?
    }

    static func retiredLinks(_ file: URL) throws -> [String: [RetiredLink]] {
        do { return try JSONDecoder().decode([String: [RetiredLink]].self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
        catch {
            throw ToolFailureError("Retired links at \(file.path) are unreadable: " + error.localizedDescription,
                effects: .unknown, owner: file.path, code: "agent_retired_links_unavailable",
                instruction: "Repair the named retired-link dictionary from retained evidence; preserve its contact IDs, Trust and Desk switches.")
        }
    }

    /// The same agent relinked keeps the levers the user set on it (Trust's elevation, the Desk): a contact added on a link that a contact
    /// left, in this save or an earlier one, takes that contact's levers as they last were. Nothing is raised that the user had not set,
    /// and elevation only follows where it can stand (the new contact's own credential holds).
    func carryLevers(from previous: [AgentPeerContact], to peers: [AgentPeerContact],
                             retired: [String: [RetiredLink]]) -> [AgentPeerContact] {
        let before = Set(previous.map(\.id)), now = Set(peers.map(\.id))
        var retired = retired
        for old in previous where !now.contains(old.id) {
            retired[Self.linkKey(old), default: []].append(RetiredLink(id: old.id, allowElevation: old.allowElevation, readsDesk: old.readsDesk))
        }
        let added = peers.filter { !before.contains($0.id) }
        var out = peers
        for (index, peer) in out.enumerated() where !before.contains(peer.id) {
            let key = Self.linkKey(peer)
            guard added.count(where: { Self.linkKey($0) == key }) == 1, let last = retired[key]?.last(where: { $0.id != peer.id }) else { continue }
            if peer.readsDesk == nil, last.readsDesk == true { out[index].readsDesk = true }
            if peer.allowElevation == nil, last.allowElevation == true {
                out[index].allowElevation = true
                if out[index].elevationUnavailable(peers: out) != nil { out[index].allowElevation = nil }
            }
        }
        return out
    }

    static func clearRetired(_ id: String, file: URL) throws {
        var held = try retiredLinks(file)
        guard held.values.contains(where: { $0.contains(where: { $0.id == id }) }) else { return }
        held = held.mapValues { $0.filter { $0.id != id } }.filter { !$0.value.isEmpty }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try SwiftNativePersistenceCore.writeDataAtomicDurable(try encoder.encode(held), to: file)
    }

}
