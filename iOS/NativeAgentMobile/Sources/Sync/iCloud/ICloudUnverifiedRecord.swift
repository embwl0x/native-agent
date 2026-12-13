import Foundation
import NativeAgentShared
// Blueprint: | `ICloudUnverifiedRecord.swift` | Retained unverified signed transport record |

struct ICloudUnverifiedRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let sender: String
    let timestamp: Date
    let reason: String
    let pairingVersion: Int64
    let keyDigest: String
}
