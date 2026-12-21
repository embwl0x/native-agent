import Foundation
import NativeAgentShared
// Blueprint: | `SimpleViewMode+Preferences.swift` | Stored key and app settings for simple view mode |

extension SimpleViewMode {
    public static func checkedCurrent(_ defaults: UserDefaults = .standard) throws -> String {
        if let value = defaults.object(forKey: key) {
            guard let saved = value as? String, choices.contains(saved) else { throw QuietSettingError.unreadable(
                "The saved view is not a current view. Choose simple, advanced, agent or hud explicitly.") }
            return saved
        }
        return simple
    }
}
