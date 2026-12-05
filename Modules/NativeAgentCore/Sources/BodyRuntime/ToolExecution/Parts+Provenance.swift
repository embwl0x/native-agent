import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `Parts+Provenance.swift` | Author and steering attribution |

extension Parts {
    /// Untrusted steering remains provenance of the authoring turn; a trusted initiating peer is provenance, never authorship.
    public func origin(steeredBy steer: [String]) -> JSONValue {
        let peers = steer.filter { !CapabilityLifecycle.ownerTrusts(root, $0) }
        return peers.isEmpty ? .object(["by": .string("hers")])
            : .object(["by": .string("peer"), "peers": .array(peers.map(JSONValue.string))])
    }

    static func originKind(_ value: JSONValue?) -> String? {
        let fields = fields(value ?? .null)
        switch fields["by"]?.stringValue {
        case "hers"?: return "hers"
        case "peer"?:
            // Every peer a nonempty string: a malformed list is no origin, never filtered.
            guard case .array(let peers)? = fields["peers"], !peers.isEmpty,
                  peers.allSatisfy({ if case .string(let peer) = $0 { !peer.isEmpty } else { false } }) else { return nil }
            return "peer"
        default: return nil
        }
    }

    /// Later saves retain attribution to any peer the user still distrusts. Keeping that version requires the user's decision.
    /// A nil entry marks a missing origin and counts as an unrecorded peer.
    func merged(_ origins: [JSONValue?]) -> JSONValue {
        var peers: [String] = []
        for given in origins.isEmpty ? [nil] : origins {
            guard let kind = Self.originKind(given) else { peers.append("unrecorded"); continue }
            let recorded = Self.fields(given ?? .null)
            if kind == "peer" { peers += JSONValue.stringArray(recorded["peers"]).filter { !CapabilityLifecycle.ownerTrusts(root, $0) } }
        }
        var seen: Set<String> = []
        peers = peers.filter { seen.insert($0).inserted }
        return peers.isEmpty ? origin(steeredBy: []) : .object(["by": .string("peer"), "peers": .array(peers.map(JSONValue.string))])
    }

    static func recorded(_ row: [String: JSONValue]?) -> [JSONValue?] {
        guard let row, row["origin"] != nil || row["codeFingerprint"] != nil else { return [] }
        return [row["origin"]]
    }

    public func voices(_ row: [String: JSONValue]) -> [String] {
        guard row["origin"] != nil, case .object(let origin) = merged([row["origin"]]) else { return [] }
        return JSONValue.stringArray(origin["peers"])
    }
}
