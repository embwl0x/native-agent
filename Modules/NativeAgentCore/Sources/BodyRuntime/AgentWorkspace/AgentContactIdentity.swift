import Foundation
// Blueprint: | `AgentContactIdentity.swift` | Read checked peer identities and exact display names |

/// Identity merges only through explicit association, never a product, vendor or host name.
public struct AgentContactIdentity: Sendable {
    public let aliases: [String: String]
    public let doors: [String: String]
    let peers: [[String: String]]

    package var peerNames: [String: String] {
        Dictionary(uniqueKeysWithValues: peers.compactMap { peer in
            guard let id = peer["id"], let name = peer["name"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            return ("peer:" + id, name)
        })
    }

    package init(peers: [[String: String]], handles: [String: [String]] = [:]) {
        self.peers = peers
        let byID = Dictionary(uniqueKeysWithValues: peers.compactMap { peer in peer["id"].map { ($0, peer) } })
        func who(_ id: String) -> String { byID[id]?["who"].flatMap { byID[$0] == nil ? nil : $0 } ?? id }
        func key(_ who: String) -> String { handles[who]?.first?.lowercased() ?? "peer:" + who }
        var aliases: [String: String] = [:], doors: [String: String] = [:]
        for (id, peer) in byID {
            let whoID = who(id), name = key(whoID)
            if name != "peer:" + id { aliases["peer:" + id] = name }
            if whoID == id { for handle in handles[id] ?? [] { aliases[handle.lowercased()] = name } }
            guard name != "peer:" + id, let url = peer["endpoint"].flatMap(URL.init(string:)) else { continue }
            doors["peer:" + id] = (peer["name"] ?? url.host ?? "") + (url.scheme == "acp" ? " (ACP)" : url.scheme == "mcp" ? " (MCP)" : "")
        }
        self.aliases = aliases; self.doors = doors
    }

    public func canonical(_ agent: String) -> String { aliases[agent] ?? agent }
    public func members(_ agent: String) -> [String] {
        let brain = canonical(agent)
        return Array(Set([agent, brain] + aliases.keys.filter { aliases[$0] == brain })).sorted()
    }
    public func owners(_ owner: String) -> [String] {
        members(peers.contains { $0["id"] == owner } ? "peer:" + owner : owner).map {
            $0.hasPrefix("peer:") ? String($0.dropFirst(5)) : $0
        }
    }
}
