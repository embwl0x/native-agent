import Foundation
import NativeAgentShared
// Blueprint: | `SimpleViewMode+Preferences.swift` | Stored key and app settings for simple view mode |

extension SimpleViewMode {
    public static func checkedCurrent(_ defaults: UserDefaults = .standard) throws -> String {
        if let value = defaults.object(forKey: key) {
            guard let saved = value as? String, choices.contains(saved) else { throw QuietSettingError.unavailable(
                "The saved view is not a current view. Choose simple, advanced or agent explicitly.") }
            return saved
        }
        return simple
    }

    public static func resolved(_ raw: String) -> String {
        // The AppStorage argument makes SwiftUI observe changes; the checked preference owner decides the value, including invalid stored types.
        current
    }

    public static var readFailure: String? {
        do { _ = try checkedCurrent(); return nil }
        catch { return error.localizedDescription }
    }

    public static var current: String {
        do { return try checkedCurrent() }
        catch { return "unavailable" }
    }

    public static var isShowing: Bool { current == simple }

    public static func settle(_ defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(simple, forKey: key)
    }
}
