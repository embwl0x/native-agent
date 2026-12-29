import Foundation
import NativeAgentCore
// Blueprint: | `AgentContactIdentity+PeerStore.swift` | Peer identity and handles projected from the checked contact store. |

extension AgentContactIdentity {
    public init(dataRoot: URL, peers: [AgentPeerContact]? = nil) throws {
        let contacts = try peers ?? AgentPeerStore(dataRoot: dataRoot).list()
        self.init(contacts: contacts)
    }
    public init(contacts: [AgentPeerContact]) {
        var seen = Set(contacts.map(\.id)), ambiguous = seen
        for peer in contacts {
            for id in peer.earlierTranscripts ?? [] where !seen.insert(id).inserted { ambiguous.insert(id) }
        }
        var earlier: [String: [String]] = [:]
        for peer in contacts {
            earlier[peer.id] = peer.earlierTranscripts?.filter { AgentPeerStore.validID($0) && !ambiguous.contains($0) }
        }
        self.init(peers: contacts.map { peer in
            ["id": peer.id, "name": peer.name, "who": peer.who, "endpoint": peer.endpoint.absoluteString,
             "transport": peer.transport.rawValue].compactMapValues { $0 }
        }, handles: Dictionary(uniqueKeysWithValues: contacts.map { ($0.id, $0.handles ?? []) }), earlier: earlier)
    }
}
