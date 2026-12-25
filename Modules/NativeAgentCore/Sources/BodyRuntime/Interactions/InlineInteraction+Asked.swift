import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `InlineInteraction+Asked.swift` | What a card asks: a grant is everything a yes would hold, each macOS permission by its owner's one name, reading and changing told apart only where they are granted apart; a choice is its question and options, and its own scheduled work |

extension InlineInteraction {
    var asksForAccount: Bool {
        switch kind {
        case .apiKey: return secret == nil
        case .modelChoice: return options.isEmpty
        default: return false
        }
    }

    public func asksSamePermission(as other: Self) -> Bool {
        kind == .permission && grant == other.grant
    }

    var grant: String? {
        switch kind {
        case .permission:
            let things = Set(allTargets.map { target in
                let switched = MacIntegrationID.all.contains(target)
                let named = switched || InlineInteractionRegistry.isMacControlCategory(target) ? target
                    : SystemPermissionPreflight.grantTarget(target) ?? target
                return switched || SystemPermissionPreflight.cardSettingsCapability(target) == .calendars
                    ? named + "=" + (mode ?? .readWrite).rawValue : named
            })
            return "permission:" + things.sorted().joined(separator: ",")
        case .connector:
            return "connector:" + ConnectorSetup.canonicalID(target) + (pairingPhone.map { " " + $0 } ?? "")
        case .capability:
            return "capability:" + target
        case .apiKey:
            guard let secret else { return "provider:" + InlineInteractionRegistry.canonicalProviderID(target) }
            return target + " " + secret.grant
        case .choose, .modelChoice, .unknown:
            return nil
        }
    }

    func question(in metadata: [String: JSONValue]) -> String {
        if let grant { return grant }
        let asked: String
        switch kind {
        case .choose: asked = metadata["choiceSubject"]?.stringValue ?? id
        case .modelChoice: asked = target + ":" + options.map(\.id).sorted().joined(separator: ",")
        default: asked = id
        }
        let work = metadata["envelope"]?.objectValue?["workIdentity"]?.stringValue ?? ""
        return kind.rawValue + ":" + asked + (work.hasPrefix("carry.") || work.hasPrefix("wake:") ? " " + work : "")
    }
}
