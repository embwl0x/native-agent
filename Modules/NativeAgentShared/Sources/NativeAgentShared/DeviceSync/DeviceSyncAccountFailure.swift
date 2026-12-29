import Foundation
// Blueprint: | `DeviceSyncAccountFailure.swift` | CloudKit account refusal and retry eligibility |

public struct DeviceSyncAccountFailure: Error, LocalizedError, Sendable, Codable, Equatable {
    public let code: Int
    public let detail: String

    public static let macMessage = """
        iCloud sign-in needs attention on this Mac (System Settings → Apple Account); \
        phone messages can't arrive until it's fixed
        """
    public static let phoneMessage = "I can’t use iCloud — check Apple Account in Settings on this \(PhoneDevice.name)."

    public var errorDescription: String? { detail }
}
