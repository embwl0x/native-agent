import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `AppActions+FaceAuthority.swift` | What a page's call does, answered from this catalog for the marks `PartFaces` puts on what it sends a renderer. It carries authority when it is an action the catalog does not know, an irreversible one, one the user owns or reaches, one that takes or writes a secret, stages an approval or moves money, and a `setting.set` on a setting the registry decides for the user (owner-only, on Trust, or carrying a decision check that is not the mind's own) or does not know. It only looks when it carries none and its action is a read whose capabilities are all reads, or a `pane.show` that opens a Make piece or the table, which a press may do as it opens any other place. It grants when its action declares so (`AppAction.grants`), is unknown, or sets such a setting. No answer when the catalog or the settings cannot be read |

extension AppActions {
    @MainActor public static func faceAuthority(host: any SettingsHost) -> PartFaces.Authority? {
        let actions: [AppAction]
        let settings: [QuietSetting]
        do { actions = try all; settings = try SettingsActions.all(host: host) } catch { return nil }
        let weighty: CapabilitySet = [.credentialWrite, .approvalStage, .money, .systemPermissionReset]
        let reads: CapabilitySet = [.toolCall, .safeRead, .appDataRead, .catalogRead, .networkRead, .networkPublic, .networkLocalhost]
        let verdicts = Dictionary(actions.map { action in
            let carries = action.irreversible || action.isPersonOwned || action.reach == .person || !action.secretArgs.isEmpty
                || !action.capabilities.isDisjoint(with: weighty)
            return (action.id.lowercased(), PartFaces.Mark(carries: carries, looks: !carries && action.read && action.capabilities.isSubset(of: reads),
                                                          grants: action.grants))
        }, uniquingKeysWith: { first, _ in first })
        let plain = Set(settings.filter { !($0.ownerOnly || $0.page == "trust" || ($0.check != nil && !$0.mindOwned)) }
            .map { $0.id.lowercased() })
        return { call in
            let key = call.action.lowercased()
            guard let id = verdicts[key] != nil ? key : ToolNameAliases.appAction(key)?.lowercased(), let mark = verdicts[id] else {
                return .init(carries: true, looks: false, grants: true)
            }
            if id == "pane.show", !mark.carries, ["make", "table"].contains(call.args["view"]?.stringValue) {
                return .init(carries: false, looks: true, grants: mark.grants)
            }
            guard id == "setting.set" else { return mark }
            let known = call.args["setting"]?.stringValue.map { plain.contains($0.lowercased()) } == true
            return .init(carries: !known, looks: false, grants: !known)
        }
    }
}
