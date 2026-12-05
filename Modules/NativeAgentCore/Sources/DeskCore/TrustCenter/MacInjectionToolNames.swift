import Foundation
// Blueprint: | `MacInjectionToolNames.swift` | Classify tool names for injection and replay |

/// Current wake-tool classification for injection handling and approval replay. PermissionLaw owns authority; this vocabulary only maps tool names to wake.
public enum MacInjectionToolNames {
    public static let canonical: [String: String] = [
        "mac_wake": "wake",
        "mac.wake": "wake",
    ]

    public static func isInjectionTool(_ toolName: String) -> Bool {
        canonical[toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] != nil
    }

    public static func action(forTool toolName: String) -> String? {
        canonical[toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }
}
