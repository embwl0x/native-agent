import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `AppActions+FaceAuthority.swift` | Whether a page's call carries authority, answered from this catalog for the marks `PartFaces` puts on what it sends a renderer: an action the catalog does not know, an irreversible one, one the user owns or reaches, one that takes or writes a secret, stages an approval or moves money, and a `setting.set` on a setting the registry decides for the user (owner-only, on Trust, or carrying a decision check that is not the mind's own) or does not know; nothing when the catalog or the settings cannot be read |

extension AppActions {
    @MainActor public static func faceAuthority(host: any SettingsHost) -> PartFaces.Authority? {
        let actions: [AppAction]
        let settings: [QuietSetting]
        do { actions = try all; settings = try SettingsActions.all(host: host) } catch { return nil }
        let weighty: CapabilitySet = [.credentialWrite, .approvalStage, .money, .systemPermissionReset]
        let verdicts = Dictionary(actions.map { action in
            (action.id.lowercased(), action.irreversible || action.isPersonOwned || action.reach == .person || !action.secretArgs.isEmpty
                || !action.capabilities.isDisjoint(with: weighty))
        }, uniquingKeysWith: { first, _ in first })
        let plain = Set(settings.filter { !($0.ownerOnly || $0.page == "trust" || ($0.check != nil && !$0.mindOwned)) }
            .map { $0.id.lowercased() })
        return { call in
            let key = call.action.lowercased()
            guard let id = verdicts[key] != nil ? key : ToolNameAliases.appAction(key)?.lowercased(), let carries = verdicts[id] else {
                return true
            }
            guard id == "setting.set" else { return carries }
            guard let setting = call.args["setting"]?.stringValue?.lowercased() else { return true }
            return !plain.contains(setting)
        }
    }
}
