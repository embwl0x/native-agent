import Foundation
// Blueprint: | `DevicePushRegistration.swift` | The two things iCloud can wake a device for, and the dated outcome of asking for each |

public enum DevicePushRegistration: String, CaseIterable, Sendable {
    case messages, alerts
}

public struct DevicePushReading: Equatable, Sendable {
    public let at: Date
    public let failure: String?

    public init(at: Date, failure: String?) {
        self.at = at
        self.failure = failure
    }
}
