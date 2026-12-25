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

    var line: String? {
        switch self {
        case .here, .phoneStorage: nil
        case .notPublished:
            "I can’t find your Mac’s pairing key in iCloud yet. \(NAPairingConfirmation.noAnswer) Then tap Check for Mac."
        case .offline: "This iPhone is offline. Connect it to Wi-Fi or cellular, then tap Check for Mac."
        case .account:
            "I can’t use iCloud on this iPhone. In Settings, sign in with your Mac’s Apple Account, then tap Check for Mac."
        case .installation: "This copy of NativeAgent isn’t allowed to use iCloud. Install the current version on this iPhone."
        case .service: "iCloud couldn’t give me your Mac’s key. Tap Check for Mac to try again."
        }
    }
}
