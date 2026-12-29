import Foundation
import NativeAgentShared
// Blueprint: | `OutgoingStop.swift` | Why a saved message stopped, in the words shown beside it, and the one signal that starts it again |

struct OutgoingStop: Codable, Equatable, Sendable {
    enum Cause: String, Codable, Sendable {
        case connection, service, account, cloudStorage, phoneStorage, content, pairing, mac, user
        case conversation = "oldMac"
    }

    let cause: Cause
    var detail: String? = nil

    var notice: String { cause == .user || cause == .conversation || mayHaveArrived ? line : "Not sent. \(line)" }

    var line: String {
        switch cause {
        case .connection: MacWait.cloud.line
        case .service: "I couldn’t confirm delivery. Tap Send to try again."
        case .account: MacWait.account.line
        case .cloudStorage: "iCloud was full. Retry this message when there’s room."
        case .phoneStorage: detail ?? "This \(PhoneDevice.name) couldn't save this. Free some space, then tap Send."
        case .content: detail ?? "This can't be sent as it is. Remove it and send it another way."
        case .pairing: "Waiting for your Mac's pairing. Check Connection in Settings."
        case .mac: detail ?? "Your Mac didn't take this. Tap Send to try again."
        case .conversation: MacWait.missing.line
        case .user: detail ?? "Not sent. Tap Send when you're ready."
        }
    }
}

extension OutgoingStop {
    var isCloudBlock: Bool { cause == .account || cause == .cloudStorage }

    var mayHaveArrived: Bool { cause == .connection || cause == .service }

    var holdsThoseBehind: Bool { [.connection, .account, .pairing, .conversation].contains(cause) }

    init(_ error: any Error) {
        switch error {
        case let error as OutgoingAttachments.Unreadable: self = error.stop
        case let error as ZoneFailure: self.init(cause: error == .missing ? .conversation : .service)
        case let error as DeviceSyncSendOutcomeUnknown: self.init(error.cause ?? DeviceSyncError.conflict)
        case let error as DeviceSyncError:
            switch error {
            case .transient: self.init(cause: .connection)
            case .account, .unauthorized: self.init(cause: .account)
            case .quotaExceeded: self.init(cause: .cloudStorage)
            case .payloadTooLarge:
                self.init(cause: .content, detail: "This is too large to send. Remove it and send something smaller.")
            case .pairedElsewhere: self.init(cause: .pairing)
            case .notConfigured, .conflict, .underlying, .supersededStatusWrite: self.init(cause: .service)
            }
        case let error as BridgeError:
            switch error {
            case .containerUnavailable: self.init(cause: .connection)
            case .missingPairingSecret: self.init(cause: .pairing)
            }
        case let error as SyncError:
            switch error {
            case .notSetup: self.init(cause: .connection)
            case .notSigned, .busy, .sendFailed: self.init(cause: .pairing)
            case .persistence: self.init(cause: .phoneStorage)
            case .macRejected(let words), .unsupported(let words), .approvalRequired(let words, _), .responseUnconfirmed(let words):
                self.init(cause: .mac, detail: words)
            }
        case is CancellationError: self.init(cause: .connection)
        case is CocoaError: self.init(cause: .phoneStorage)
        default:
            let failure = error as NSError
            self.init(cause: failure.domain == "VoiceNote" ? .content : .service,
                      detail: failure.domain == "VoiceNote" ? failure.localizedDescription : nil)
        }
    }
}

enum OutgoingSignal {
    case path, contact, account, pairing, conversation

    func ends(_ cause: OutgoingStop.Cause) -> Bool {
        switch self {
        case .path: cause == .connection || cause == .service
        case .contact: cause == .connection || cause == .account
        case .account: cause == .account
        case .pairing: cause == .pairing
        case .conversation: cause == .conversation || cause == .connection
        }
    }
}
