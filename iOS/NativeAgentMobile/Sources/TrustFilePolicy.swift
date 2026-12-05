// Blueprint: | `TrustFilePolicy.swift` | Received file grants and denials |

struct TrustFilePolicy: Codable, Hashable, Sendable {
    var requireBackupBeforeWrite: Bool?
    var outsideWorkspaceDefault: String?
}
