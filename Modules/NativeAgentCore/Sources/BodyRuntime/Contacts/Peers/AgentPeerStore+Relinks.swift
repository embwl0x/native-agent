import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `AgentPeerStore+Relinks.swift` | Ordered contact identity relinking and retired conversation links. |

extension AgentPeerStore {
    func renameRelinked(from previous: [AgentPeerContact], to peers: [AgentPeerContact]) {
        let now = Set(peers.map(\.id)), before = Set(previous.map(\.id))
        let file = retiredLinks
        var retired: [String: [RetiredLink]] = [:]
        do {
            try file.edit { held in
                for old in previous where !now.contains(old.id) {
                    let links = held[Self.linkKey(old), default: []]
                    if !links.contains(where: { $0.id == old.id }) {
                        held[Self.linkKey(old)] = links + [RetiredLink(old)]
                    }
                }
                held = held.mapValues { $0.filter { !now.contains($0.id) } }.filter { !$0.value.isEmpty }
                retired = held
            }
        } catch { nativeLog("Contacts: retired links could not be kept (%@)", error.localizedDescription) }
        var renames: [(from: String, to: String)] = []
        let added = peers.filter { !before.contains($0.id) }
        for new in added {
            let key = Self.linkKey(new)
            guard let ids = retired[key], added.count(where: { Self.linkKey($0) == key }) == 1 else { continue }
            renames += ids.map(\.id).filter { $0 != new.id }.map { ("peer:" + $0, "peer:" + new.id) }
        }
        guard !renames.isEmpty else { return }
        let dataRoot = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        guard MemoryStore.usesDefaultDataRoot(dataRoot)
            || FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("memory/memory.sqlite").path) else { return }
        let pending = renames
        Self.renames.withLock { last in
            let previous = last
            last = Task {
                await previous?.value
                for rename in pending {
                    do {
                        _ = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).renamePrincipal(rename.from, to: rename.to)
                    } catch {
                        nativeLog("Contacts: memories naming %@ still name it, not %@ (%@)", rename.from, rename.to, error.localizedDescription)
                        continue
                    }
                    let id = String(rename.from.dropFirst("peer:".count))
                    do {
                        try file.edit { held in
                            held = held.mapValues { $0.filter { $0.id != id } }.filter { !$0.value.isEmpty }
                        }
                    }
                    catch { nativeLog("Contacts: %@ stays among the retired links (%@)", rename.from, error.localizedDescription) }
                }
            }
        }
    }

    private static let renames = Mutex<Task<Void, Never>?>(nil)

    static func linkKey(_ contact: AgentPeerContact) -> String {
        contact.endpoint.absoluteString + (contact.acpWorkingDirectory.map { "|" + $0 } ?? "")
    }

    struct RetiredLink: Codable, Sendable, Equatable {
        let id: String
        let allowElevation: Bool?
        let readsDesk: Bool?
        let route: String?
        let earlierTranscripts: [String]?

        init(_ peer: AgentPeerContact) {
            id = peer.id
            allowElevation = peer.allowElevation
            readsDesk = peer.readsDesk
            route = AgentConversationStore.routeFingerprint(peer)
            earlierTranscripts = peer.earlierTranscripts
        }
    }

    var retiredLinks: Kept<[String: [RetiredLink]]> {
        let file = fileURL.deletingLastPathComponent().appendingPathComponent("retired-links.json")
        return .at(file, empty: [:], form: .json([.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).namingDamage { error in
            ToolFailureError("Retired links at \(file.path) are unreadable: " + error.localizedDescription,
                effects: .unknown, owner: file.path, code: "agent_retired_links_unavailable",
                instruction: "Repair the named retired-link dictionary from retained evidence; preserve its contact IDs, Trust and Desk switches.")
        })
    }

    func carryRelinks(from previous: [AgentPeerContact], to peers: [AgentPeerContact],
                      retired: [String: [RetiredLink]]) -> [AgentPeerContact] {
        let before = Set(previous.map(\.id)), now = Set(peers.map(\.id))
        var retired = retired
        for old in previous where !now.contains(old.id) {
            retired[Self.linkKey(old), default: []].append(RetiredLink(old))
        }
        let added = peers.filter { !before.contains($0.id) }
        var out = peers
        for (index, peer) in out.enumerated() where !before.contains(peer.id) {
            let key = Self.linkKey(peer), route = AgentConversationStore.routeFingerprint(peer)
            let matches = retired[key]?.filter { $0.route == route && !now.contains($0.id) } ?? []
            if matches.count == 1, let match = matches.first, Self.hostRowID(peer.endpoint) != nil,
               peers.count(where: { AgentConversationStore.routeFingerprint($0) == route }) == 1 {
                out[index].earlierTranscripts = ([match.id] + (match.earlierTranscripts ?? [])).filter { !now.contains($0) }
            }
            guard added.count(where: { Self.linkKey($0) == key }) == 1, let last = retired[key]?.last(where: { $0.id != peer.id }) else { continue }
            if peer.readsDesk == nil, last.readsDesk == true { out[index].readsDesk = true }
            if peer.allowElevation == nil, last.allowElevation == true {
                out[index].allowElevation = true
                if out[index].elevationUnavailable(peers: out) != nil { out[index].allowElevation = nil }
            }
        }
        return out
    }
}
