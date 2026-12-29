// Blueprint: | `ChatMessageMetadata.swift` | Persisted attachment, attribution and turn metadata, what the user held as they sent the row, where the voice stopped and where a phone message joined the answer, and the views a row shows |

public struct ChatMessageMetadata: Codable, Hashable, Sendable {
    public var model: String?
    public var requestedModel: String?
    public var reasoningEffort: String?
    public var fileAccessMode: String?
    public var codexSandbox: String?
    public var error: String?
    public var providerRefusal: Bool? = nil
    public var providerRefusalDraft: Bool? = nil
    public var partial: Bool? = nil
    public var cancelled: Bool? = nil
    public var completionState: String?
    public var kind: String?
    public var toolName: String?
    public var inputJSON: String?
    public var resultSummary: String?
    public var resultStatus: String?
    public var interactionState: String?
    public var ok: Bool?
    public var durationMs: Int?
    public var beforeContent: String?
    public var afterContent: String?
    public var approvalId: String?

    public var mirrorInteractionId: String?
    public var mirrorInteractionSessionId: String?
    public var interactionMirror: (sessionID: String, interactionID: String)? {
        guard kind == "interaction_mirror", let mirrorInteractionId, let mirrorInteractionSessionId
        else { return nil }
        return (mirrorInteractionSessionId, mirrorInteractionId)
    }
    public var attachments: [PersistedAttachment]?
    public var shown: [PersistedAttachment]?
    public var attribution: MessageAttribution?
    public var origin: ChatMessageOriginMetadata?
    public var envelope: ChatMessageOriginMetadata?
    public var workingCommentaryChars: Int?
    public var turnTraceId: String?
    public var mechanicalKind: String?
    public var failureWork: String?
    public var awaitingConsumption: Bool?
    public var receivingRun: String?
    public var terminalState: String?
    public var views: [ShownView]?
    public var inHand: InHand?
    public var answerEdge: AnswerEdge.Saved?
    public var readOn: HeardTo.Return?
    public var heardTo: HeardTo?
    public var crossedOutcome: TranscriptQuietLine?
    public var joinedAfter: SpokenPosition?
    public var draftRevision: DraftRevision?
    public var receiptActs: [ReceiptAct]?
    public var undoSteps: [UndoStep]?
    public var undone: [String: UndoEnding]?
    public var answersDelivery: String?
    public var replyBody: [Int]?

    enum CodingKeys: String, CodingKey {
        case model, requestedModel, reasoningEffort, fileAccessMode, codexSandbox, error, partial, cancelled, completionState, failureWork
        case terminalState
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
        case attachments, shown
        case origin, attribution
        case workingCommentaryChars
        case turnTraceId, views, inHand, heardTo, readOn, joinedAfter, answerEdge
    }

    public init() {}

    public var syntheticUserRowPersisted: Bool?
    public var syntheticInputHadAttachments: Bool?

    static let partly = CodingUserInfoKey(rawValue: "nativeagent.metadata.partly")!

    private enum RetainedKeys: String, CodingKey {
        case toolName, resultSummary, resultStatus, approvalId, inputJSON
        case interaction, interactionId, interactionSessionId, envelope, mechanicalKind, awaitingConsumption, receivedBy
        case crossedOutcome, receiptEvidence, codexCompletion, answerFor, undone, undoSteps, draftRevision, replyBody
    }
    private struct Receiver: Decodable { let run: String }
    private struct Evidence: Decodable { let ops: [ReceiptAct]? }
    private struct Completion: Decodable { let deliveryId: String? }
    private struct InteractionState: Decodable {
        struct State: Decodable { let name: String }
        let state: State
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let retained = try decoder.container(keyedBy: RetainedKeys.self)
        let partly = decoder.userInfo[Self.partly] != nil
        func read<Key: CodingKey, Value: Decodable>(_ container: KeyedDecodingContainer<Key>, _ key: Key, as type: Value.Type = Value.self) throws -> Value? {
            do { return try container.decodeIfPresent(type, forKey: key) } catch where partly { return nil }
        }
        func toolString(_ key: CodingKeys, _ retainedKey: RetainedKeys) throws -> String? {
            if fields.contains(key) { return try read(fields, key) }
            return try read(retained, retainedKey)
        }
        model = try read(fields, .model)
        requestedModel = try read(fields, .requestedModel)
        reasoningEffort = try read(fields, .reasoningEffort)
        fileAccessMode = try read(fields, .fileAccessMode)
        codexSandbox = try read(fields, .codexSandbox)
        providerRefusal = try read(fields, .providerRefusal)
        providerRefusalDraft = try read(fields, .providerRefusalDraft)
        kind = try read(fields, .kind)
        toolName = try toolString(.toolName, .toolName)
        resultSummary = try toolString(.resultSummary, .resultSummary)
        resultStatus = try toolString(.resultStatus, .resultStatus)
        approvalId = try toolString(.approvalId, .approvalId)
        inputJSON = try toolString(.inputJSON, .inputJSON)
        interactionState = try read(retained, .interaction, as: InteractionState.self)?.state.name
        mirrorInteractionId = try read(retained, .interactionId)
        mirrorInteractionSessionId = try read(retained, .interactionSessionId)
        mechanicalKind = try read(retained, .mechanicalKind)
        awaitingConsumption = try read(retained, .awaitingConsumption)
        receivingRun = try read(retained, .receivedBy, as: Receiver.self)?.run
        terminalState = try read(fields, .terminalState)
        ok = try read(fields, .ok)
        durationMs = try read(fields, .durationMs)
        beforeContent = try read(fields, .beforeContent)
        afterContent = try read(fields, .afterContent)
        workingCommentaryChars = try read(fields, .workingCommentaryChars)
        attribution = try read(fields, .attribution, as: MessageAttribution.self) ?? (partly && fields.contains(.attribution) ? .unknown : nil)
        if fields.contains(.origin) {
            do { origin = try fields.decode(ChatMessageOriginMetadata.self, forKey: .origin) }
            catch { origin = ChatMessageOriginMetadata(surface: "unreadable") }
        }
        if retained.contains(.envelope) {
            do { envelope = try retained.decode(ChatMessageOriginMetadata.self, forKey: .envelope) }
            catch { envelope = ChatMessageOriginMetadata(surface: "unreadable") }
        }
        receiptActs = (try? retained.decodeIfPresent(Evidence.self, forKey: .receiptEvidence))?.ops
        undoSteps = try? retained.decodeIfPresent([UndoStep].self, forKey: .undoSteps)
        undone = try? retained.decodeIfPresent([String: UndoEnding].self, forKey: .undone)
        if retained.contains(.replyBody) { replyBody = (try? retained.decode([Int].self, forKey: .replyBody)) ?? [] }
        answersDelivery = (try? retained.decodeIfPresent(Completion.self, forKey: .codexCompletion))?.deliveryId
            ?? (try? retained.decodeIfPresent(String.self, forKey: .answerFor))
        turnTraceId = try read(fields, .turnTraceId)
        views = try read(fields, .views)
        inHand = try? fields.decodeIfPresent(InHand.self, forKey: .inHand)
        answerEdge = try? fields.decodeIfPresent(AnswerEdge.Saved.self, forKey: .answerEdge)
        crossedOutcome = try? retained.decodeIfPresent(TranscriptQuietLine.self, forKey: .crossedOutcome)
        readOn = try? fields.decodeIfPresent(HeardTo.Return.self, forKey: .readOn)
        heardTo = try? fields.decodeIfPresent(HeardTo.self, forKey: .heardTo)
        joinedAfter = try? fields.decodeIfPresent(SpokenPosition.self, forKey: .joinedAfter)
        draftRevision = try? retained.decodeIfPresent(DraftRevision.self, forKey: .draftRevision)
        attachments = try read(fields, .attachments)
        shown = try read(fields, .shown)
        completionState = try read(fields, .completionState)
        failureWork = try read(fields, .failureWork)
        error = try read(fields, .error)
        partial = try read(fields, .partial)
        cancelled = try read(fields, .cancelled)
    }
}
