import Foundation

// Blueprint: | `MobileAppSettings.swift` | `MobileAppSetting`: owner-projected settings; unavailable rows retain read failures |

public struct MobileAppSetting: Codable, Identifiable, Sendable, Equatable {
    public var id: String
    public var page: String
    public var label: String
    public var type: String
    public var choices: [String]
    public var writable: Bool
    public var value: String?
    public var unavailableReason: String?

    public init(id: String, page: String, label: String, type: String,
                choices: [String], writable: Bool, value: String?, unavailableReason: String? = nil) {
        self.id = id; self.page = page; self.label = label; self.type = type
        self.choices = choices; self.writable = writable; self.value = value
        self.unavailableReason = unavailableReason
    }
}
