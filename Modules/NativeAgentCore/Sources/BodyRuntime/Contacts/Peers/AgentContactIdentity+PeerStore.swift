import Foundation
import NativeAgentCore
// Blueprint: | `AgentContactIdentity+PeerStore.swift` | Peer identity and handles projected from the checked contact store. |

extension AgentContactIdentity {
    public init(dataRoot: URL, peers: [AgentPeerContact]? = nil) throws {
        let contacts = try peers ?? AgentPeerStore(dataRoot: dataRoot).read()
        self.init(contacts: contacts)
    }
    public init(contacts: [AgentPeerContact]) {
        self.init(peers: contacts.map { peer in
            ["id": peer.id, "name": peer.name, "who": peer.who, "endpoint": peer.endpoint.absoluteString,
             "transport": peer.transport.rawValue].compactMapValues { $0 }
        }, handles: Dictionary(uniqueKeysWithValues: contacts.map { ($0.id, $0.handles ?? []) }))
    }
}
