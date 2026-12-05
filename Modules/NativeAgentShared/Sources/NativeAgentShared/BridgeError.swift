import Foundation
// Blueprint: | `BridgeError.swift` | iCloud container and pairing failures |

public enum BridgeError: LocalizedError, Sendable {
    case containerUnavailable
    case missingPairingSecret

    public var errorDescription: String? {
        switch self {
        case .containerUnavailable:
            return "iCloud container unavailable. Make sure iCloud Drive is enabled."
        case .missingPairingSecret:
            return "iCloud pairing key is missing. Re-pair this device from NativeAgent on the Mac."
        }
    }
}
