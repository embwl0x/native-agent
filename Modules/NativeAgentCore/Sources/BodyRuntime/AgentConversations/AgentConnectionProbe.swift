import Foundation
// Blueprint: | `AgentConnectionProbe.swift` | Bounded connection challenge and observed return evidence. |

struct AgentConnectionProbe: Codable, Sendable, Equatable {
    let nonce: String
    let endpoint: URL
    let credentialKey: String?
    let expiresAt: Date
    var receivedAt: String?
}
