import CloudKit
import Foundation
import NativeAgentShared
// Blueprint: | `PairingKeyRead.swift` | What the last read of the Mac's pairing key came to, and the one next step each outcome leaves |

enum PairingKeyRead: Equatable, Sendable {
    case here, notPublished, offline, account, installation, phoneStorage, service

    init(_ error: any Error) {
        switch (error as? CKError)?.code {
        case .unknownItem: self = .notPublished
        case .networkUnavailable, .networkFailure: self = .offline
        case .notAuthenticated, .accountTemporarilyUnavailable, .managedAccountRestricted: self = .account
        case .badContainer, .badDatabase, .missingEntitlement, .permissionFailure: self = .installation
        default: self = .service
        }
    }

    func line(_ check: String) -> String? {
        switch self {
        case .here, .phoneStorage: nil
        case .notPublished:
            "Open NativeAgent on your Mac with the same iCloud account. Then tap \(check)."
        case .offline: "This \(PhoneDevice.name) is offline. Connect it to Wi-Fi or cellular, then tap \(check)."
        case .account:
            "I can’t use iCloud on this \(PhoneDevice.name). In Settings, sign in with your Mac’s Apple Account, then tap \(check)."
        case .installation: "This copy of NativeAgent isn’t allowed to use iCloud. Install the current version on this \(PhoneDevice.name)."
        case .service: "iCloud couldn’t give me your Mac’s key. Tap \(check) to try again."
        }
    }
}
