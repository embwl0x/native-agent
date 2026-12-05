import PersistenceCore
// Blueprint: | `ApprovedChatToolReplay.swift` | Verified approval replay inputs and origin bindings |

/// Call and origin equality grant no authority. Injection replay must verify and spend the canonical approval before minting.
/// SecurityCenter, file access and effect-time validation still apply.
public struct ApprovedChatToolReplay: Sendable, Equatable {
    public let approvalID: String
    public let tool: String
    public let surface: String
    public let input: [String: JSONValue]
    public let verifiedSessionID: String?
    public let verifiedChatID: String?
    public let verifiedUserID: String?

    public init(
        approvalID: String,
        tool: String,
        surface: String,
        input: [String: JSONValue],
        verifiedSessionID: String?,
        verifiedChatID: String?,
        verifiedUserID: String?
    ) {
        self.approvalID = approvalID
        self.tool = tool
        self.surface = surface
        self.input = input
        self.verifiedSessionID = verifiedSessionID
        self.verifiedChatID = verifiedChatID
        self.verifiedUserID = verifiedUserID
    }

}
