// Blueprint: | `NADeviceRole.swift` | Mac and phone sync roles and inbound direction |

public enum NADeviceRole: String, Sendable, Codable, CaseIterable {
    case mac
    case ios

    public var inboundDirection: NAChatDirection {
        self == .mac ? .ios2mac : .mac2ios
    }
}
