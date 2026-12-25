import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MessageAttribution+Speaker.swift` | Read an admitted speaker for observation, recall and memory without changing steering |

extension MessageAttribution {
    package static func recorded(in metadata: [String: JSONValue]) -> Self? {
        guard let value = metadata["attribution"], value != .null else { return nil }
        guard let recorded = try? value.decoded(as: Self.self) else { return .unknown }
        if recorded.speaker == .owner, metadata["origin"] != nil { return .unknown }
        return recorded
    }

    package var speakerKey: String {
        switch speaker {
        case .owner: CognitiveCare.ownerKey
        case .person(let account): relay.surface + ":" + account
        case .peer(let id): "peer:" + id
        case .helper(let id): "bot:" + id
        case .myself, .body: "self"
        case .unknown: "unknown"
        }
    }

    package var observationSource: CognitiveSourceClass {
        switch speaker {
        case .owner: .userStated
        case .myself: .selfReported
        case .body: .observed
        case .person, .peer, .helper, .unknown: .imported
        }
    }

    func trustedSpeaker(_ contactTrusted: @autoclosure () -> Bool) -> Bool {
        switch speaker {
        case .owner: true
        case .peer, .helper: contactTrusted()
        case .myself, .body, .person, .unknown: false
        }
    }

    package var personLabel: String? {
        guard case .person(let account) = speaker else { return nil }
        let suffix = " on " + relay.surface.capitalized
        let identifier = account.split(separator: ":").joined(separator: " ")
        for name in [displayName, identifier, "a sender"].compactMap({ $0 }) {
            if let label = MemoryRoot.validName(name + suffix) { return label }
        }
        return nil
    }

    package func telling(dataRoot: URL) -> MemoryRoot.Telling {
        switch speaker {
        case .owner:
            let user = MemoryDataProvenance.toldByPerson(dataRoot: dataRoot)
            return .init(teller: speakerKey, name: user.by, quoted: true)
        case .myself, .body: return .init(how: .noticed)
        case .person, .peer, .helper, .unknown:
            return .init(teller: speakerKey, name: speakerName(dataRoot: dataRoot, user: nil, agent: nil))
        }
    }

    func speakerName(dataRoot: URL, user: String?, agent: String?) -> String? {
        switch speaker {
        case .owner: user
        case .myself: agent
        case .person: personLabel
        case .peer: PeerDataTaint.sourceName(dataRoot, speakerKey)
        case .helper: displayName
        case .unknown, .body: nil
        }
    }
}
