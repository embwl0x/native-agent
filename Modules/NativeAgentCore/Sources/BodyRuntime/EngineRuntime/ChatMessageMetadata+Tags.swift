import NativeAgentShared
// Blueprint: | `ChatMessageMetadata+Tags.swift` | Stored tags for setup, transcript and turn failure |

extension ChatMessageMetadata {
    /// Producers and renderers must share `isPendingApproval` vocabulary so actionable cards cannot hide in collapsed tool summaries.
    public static let approvalPendingKind = ChatTranscriptToolMessageKind.approvalPending

    public var isPendingApproval: Bool {
        kind == Self.approvalPendingKind
    }
    /// Keep retry guards off the wire; `userRowPersisted` prevents suppressing an unsaved user message.
    public static func syntheticError(
        _ message: String,
        userRowPersisted: Bool = true,
        inputHadAttachments: Bool = false
    ) -> ChatMessageMetadata {
        var metadata = ChatMessageMetadata()
        metadata.error = message
        metadata.syntheticUserRowPersisted = userRowPersisted
        metadata.syntheticInputHadAttachments = inputHadAttachments
        return metadata
    }

}

extension ChatMessageMetadata: ChatTurnFailureMetadata {}
