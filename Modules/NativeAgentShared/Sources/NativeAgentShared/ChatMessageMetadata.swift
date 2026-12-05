// Blueprint: | `ChatMessageMetadata.swift` | Persisted attachment, attribution and turn metadata |

public struct ChatMessageMetadata: Codable, Hashable, Sendable {
    public var model: String?
    public var requestedModel: String?
    public var reasoningEffort: String?
    public var fileAccessMode: String?
    public var codexSandbox: String?
    public var error: String?
    /// Refusals never regenerate directly; a proven pre-dispatch refusal may prepare a draft.
    public var providerRefusal: Bool? = nil
    public var providerRefusalDraft: Bool? = nil
    // Partial or cancelled assistant rows never count as completed replies or hide the failure bubble.
    public var partial: Bool? = nil
    public var cancelled: Bool? = nil
    /// Exact saved turn outcome prevents duplicate reply bubbles on the phone.
    public var completionState: String?
    public var kind: String?          // "tool_use" | `approvalPendingKind`
    public var toolName: String?
    /// JSON keeps heterogeneous tool arguments Codable.
    public var inputJSON: String?
    public var resultSummary: String?
    /// Row settlement, locked with its receipt; the tool fold trusts it over the receipt envelope.
    public var resultStatus: String?
    /// Decode-only interaction state outranks stale receipts when `result_status` is absent; never re-encoded.
    public var interactionState: String?
    public var ok: Bool?
    public var durationMs: Int?
    public var beforeContent: String?
    public var afterContent: String?
    public var approvalId: String?

    /// Decode-only origin of a cross-conversation card (`ApprovalChatCards.interactionMirrorKind`).
    public var mirrorInteractionId: String?
    public var mirrorInteractionSessionId: String?
    public var interactionMirror: (sessionID: String, interactionID: String)? {
        guard kind == "interaction_mirror", let mirrorInteractionId, let mirrorInteractionSessionId
        else { return nil }
        return (mirrorInteractionSessionId, mirrorInteractionId)
    }
    public var attachments: [PersistedAttachment]?
    /// Origin of user rows not authored by the human at this Mac; absence is never proof of human trust.
    public var origin: ChatMessageOriginMetadata?
    public var envelope: ChatMessageOriginMetadata?
    /// Engine-stamped leading pre-tool characters; user-facing bubbles keep them visible. Absent on single-round turns and user rows.
    public var workingCommentaryChars: Int?
    public var turnTraceId: String?
    /// Decode-only engine stamp: `systemRow` marks a persisted turn-failure notice, never a reply.
    public var mechanicalKind: String?
    /// Failed-turn effects: `ProviderFailure.WorkState` raw value, or "not sent" with proof it never left the Mac. Decode-only on saved rows, stamped
    /// on synthetic bubbles; Retry must preserve possible effects.
    public var failureWork: String?

    // Preserve persisted key spellings on the wire.
    enum CodingKeys: String, CodingKey {
        case model, requestedModel, reasoningEffort, fileAccessMode, codexSandbox, error, partial, cancelled, completionState, failureWork
        case providerRefusal = "provider_refusal"
        case providerRefusalDraft = "provider_refusal_draft"
        case kind
        case toolName = "tool_name"
        case resultSummary = "result_summary"
        case resultStatus = "result_status"
        case ok
        case durationMs = "duration_ms"
        case beforeContent = "before_content"
        case afterContent = "after_content"
        case approvalId = "approval_id"
        case inputJSON = "input"
        case attachments
        case origin
        case workingCommentaryChars
        case turnTraceId
    }

    public init() {}

    public var syntheticUserRowPersisted: Bool?
    /// Payload-free guard against text-only regeneration when an unsaved user row had attachments.
    public var syntheticInputHadAttachments: Bool?

    /// Retained Mac receipts use these spellings; all new encoded projections use CodingKeys. Presence chooses the schema, never a failed decode.
    private enum RetainedKeys: String, CodingKey {
        case toolName, resultSummary, resultStatus, approvalId, inputJSON
        case interaction, interactionId, interactionSessionId, envelope, mechanicalKind
    }
    private struct InteractionState: Decodable {
        struct State: Decodable { let name: String }
        let state: State
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let retained = try decoder.container(keyedBy: RetainedKeys.self)
        func toolString(_ key: CodingKeys, _ retainedKey: RetainedKeys) throws -> String? {
            if fields.contains(key) { return try fields.decodeIfPresent(String.self, forKey: key) }
            return try retained.decodeIfPresent(String.self, forKey: retainedKey)
        }
        model = try fields.decodeIfPresent(String.self, forKey: .model)
        requestedModel = try fields.decodeIfPresent(String.self, forKey: .requestedModel)
        reasoningEffort = try fields.decodeIfPresent(String.self, forKey: .reasoningEffort)
        fileAccessMode = try fields.decodeIfPresent(String.self, forKey: .fileAccessMode)
        codexSandbox = try fields.decodeIfPresent(String.self, forKey: .codexSandbox)
        providerRefusal = try fields.decodeIfPresent(Bool.self, forKey: .providerRefusal)
        providerRefusalDraft = try fields.decodeIfPresent(Bool.self, forKey: .providerRefusalDraft)
        kind = try fields.decodeIfPresent(String.self, forKey: .kind)
        toolName = try toolString(.toolName, .toolName)
        resultSummary = try toolString(.resultSummary, .resultSummary)
        resultStatus = try toolString(.resultStatus, .resultStatus)
        approvalId = try toolString(.approvalId, .approvalId)
        inputJSON = try toolString(.inputJSON, .inputJSON)
        interactionState = try retained.decodeIfPresent(InteractionState.self, forKey: .interaction)?.state.name
        mirrorInteractionId = try retained.decodeIfPresent(String.self, forKey: .interactionId)
        mirrorInteractionSessionId = try retained.decodeIfPresent(String.self, forKey: .interactionSessionId)
        mechanicalKind = try retained.decodeIfPresent(String.self, forKey: .mechanicalKind)
        ok = try fields.decodeIfPresent(Bool.self, forKey: .ok)
        durationMs = try fields.decodeIfPresent(Int.self, forKey: .durationMs)
        beforeContent = try fields.decodeIfPresent(String.self, forKey: .beforeContent)
        afterContent = try fields.decodeIfPresent(String.self, forKey: .afterContent)
        workingCommentaryChars = try fields.decodeIfPresent(Int.self, forKey: .workingCommentaryChars)
        // Unreadable provenance is a visible attribution gap, never human authorship.
        if fields.contains(.origin) {
            do { origin = try fields.decode(ChatMessageOriginMetadata.self, forKey: .origin) }
            catch { origin = ChatMessageOriginMetadata(surface: "unreadable") }
        }
        if retained.contains(.envelope) {
            do { envelope = try retained.decode(ChatMessageOriginMetadata.self, forKey: .envelope) }
            catch { envelope = ChatMessageOriginMetadata(surface: "unreadable") }
        }
        turnTraceId = try fields.decodeIfPresent(String.self, forKey: .turnTraceId)
        attachments = try fields.decodeIfPresent([PersistedAttachment].self, forKey: .attachments)
        completionState = try fields.decodeIfPresent(String.self, forKey: .completionState)
        failureWork = try fields.decodeIfPresent(String.self, forKey: .failureWork)
        error = try fields.decodeIfPresent(String.self, forKey: .error)
        partial = try fields.decodeIfPresent(Bool.self, forKey: .partial)
        cancelled = try fields.decodeIfPresent(Bool.self, forKey: .cancelled)
    }
}
