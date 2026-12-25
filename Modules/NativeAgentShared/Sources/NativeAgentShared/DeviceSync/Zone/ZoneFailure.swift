import CloudKit
import Foundation
// Blueprint: | `ZoneFailure.swift` | What iCloud says about the conversation's zone that changes what a device does next |

public enum ZoneFailure: Error, LocalizedError, Sendable, Equatable {
    case missing
    case placeExpired
    case changed
    case gone

    public static let waitingForConversation = "I can’t find our conversation in iCloud yet."

    public var errorDescription: String? {
        switch self {
        case .missing: Self.waitingForConversation
        case .placeExpired: "This device's place in the conversation is too old; it reads from the start."
        case .changed: "The other device wrote this first."
        case .gone: "That is no longer in the conversation."
        }
    }

    static func read(_ error: any Error) -> ZoneFailure? {
        if let failure = error as? ZoneFailure { return failure }
        guard let error = error as? CKError else { return nil }
        switch error.code {
        case .zoneNotFound, .userDeletedZone: return .missing
        case .changeTokenExpired: return .placeExpired
        case .serverRecordChanged: return .changed
        case .unknownItem: return .gone
        default:
            let found = (error.partialErrorsByItemID ?? [:]).values.compactMap(read)
            return found.first { $0 == .missing } ?? found.first { $0 == .changed } ?? found.first
        }
    }
}
