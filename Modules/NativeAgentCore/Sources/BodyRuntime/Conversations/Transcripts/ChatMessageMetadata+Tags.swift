import NativeAgentShared
// Blueprint: | `ChatMessageMetadata+Tags.swift` | Stored tags for setup, transcript and turn failure |

extension ChatMessageMetadata {
    public static let approvalPendingKind = ChatTranscriptToolMessageKind.approvalPending

    public var isPendingApproval: Bool {
        kind == Self.approvalPendingKind
    }

    public var isAskTakenBack: Bool { kind == ChatTranscriptToolMessageKind.approvalTakenBack }

    public static func syntheticError(
        _ message: String,
        inputHadAttachments: Bool = false
    ) -> ChatMessageMetadata {
        var metadata = ChatMessageMetadata()
        metadata.error = message
        metadata.syntheticUserRowPersisted = true
        metadata.syntheticInputHadAttachments = inputHadAttachments
        return metadata
    }

}

extension ChatMessageMetadata: ChatTurnFailureMetadata {}
