import Foundation
// Blueprint: | `NativeAgentAppChatSurfaceProfile.swift` | Production chat surface defaults and approval filing |

public enum NativeAgentAppChatSurfaceProfile: String, CaseIterable, Sendable {
    case mac
    case slack
    case telegram
    case ios
    case bridge
    case background

    public var filesApprovalsByDefault: Bool { self != .background }
}
