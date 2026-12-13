import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import MindCore
import PersistenceCore
import DeskCore
import ProviderRouting
import MacNerves
// Blueprint: | `Turn+Runtime.swift` | `Turn` holds runtime state; `ChatTurnWork` holds operation dependencies and LLMCall refinement |

private enum ResumingCheckpointPart: NativeAgentCore.TurnPart { static let unset: TurnCheckpoint? = nil }
private enum InvocationIDPart: NativeAgentCore.TurnPart { static let unset: String? = nil }
private enum StandingBotPart: NativeAgentCore.TurnPart { static let unset: BotDefinition? = nil }
private enum BotContractPart: NativeAgentCore.TurnPart { static let unset: BotChatContract? = nil }
private enum LineInstructionsPart: NativeAgentCore.TurnPart { static let unset: String? = nil }
private enum LineBirthPart: NativeAgentCore.TurnPart { static let unset: (line: String, from: AgentJob.Birth)? = nil }
private enum LineAnswerPart: NativeAgentCore.TurnPart { static let unset: String? = nil }
private enum ObservationPart: NativeAgentCore.TurnPart { static let unset: ToolLoopTraceObservation? = nil }
private enum QueryUserMessagePart: NativeAgentCore.TurnPart { static let unset: String? = nil }
private enum RequestedServiceTierPart: NativeAgentCore.TurnPart { static let unset: String? = nil }
private enum AdmissionTokenPart: NativeAgentCore.TurnPart { static let unset: UUID? = nil }

public struct ChatTurnWork: Sendable {
    package var deadlines: OperationDeadlines {
        get { toolInvocation.deadlines }
        set { toolInvocation.deadlines = newValue }
    }
    var checkpoint: TurnCheckpointWriter?
    var resumedRows: [HistoryChatMessage] = []
    var journal: DeskContinuationTurn? {
        get { toolInvocation.deskContinuation }
        set { toolInvocation.deskContinuation = newValue }
    }
    var senseReads: SenseTurnReads?
    var preparedContext: ContextPreparedTurn?
    var imageSink: LocalToolImage.Sink?
    var handsBack = false
    var admissionOnly = false
    var rehearsingContext = false
    var authoredCall: (tool: String, perform: @Sendable () async throws -> JSONValue)? {
        get { toolInvocation.authoredCall }
        set { toolInvocation.authoredCall = newValue }
    }
    var waitForInteraction: (@Sendable (InlineInteraction, String, [String: JSONValue]) async -> JSONValue)?
    var thinking = false
    var botAncestry: Set<UUID> = []
    var botOptions = BotRunOptions()
    var fit: SessionRequestFit.Handler?
    var prefixTelemetry: ConversationPrefixTelemetrySink?
    package var toolInvocation = ChatToolInvocation()

    public init(deadlines: OperationDeadlines? = nil, handsBack: Bool = false,
        admissionOnly: Bool = false,
        authoredCall: (tool: String, perform: @Sendable () async throws -> JSONValue)? = nil,
        waitForInteraction: (@Sendable (InlineInteraction, String, [String: JSONValue]) async -> JSONValue)? = nil,
        botAncestry: Set<UUID> = [],
        journal: DeskContinuationTurn? = nil,
        toolInvocation: ChatToolInvocation = .init()
    ) {
        self.toolInvocation = toolInvocation
        if let deadlines { self.deadlines = deadlines }
        self.handsBack = handsBack
        self.admissionOnly = admissionOnly
        if let authoredCall { self.authoredCall = authoredCall }
        self.waitForInteraction = waitForInteraction
        self.botAncestry = botAncestry
        if let journal { self.journal = journal }
    }

    func with<Value>(_ path: WritableKeyPath<ChatTurnWork, Value>, _ value: Value) -> ChatTurnWork {
        var work = self
        work[keyPath: path] = value
        return work
    }

    var invocation: ChatToolInvocation {
        var invocation = toolInvocation
        invocation.preparedContext = preparedContext ?? invocation.preparedContext
        invocation.imageSink = imageSink ?? invocation.imageSink
        invocation.senseReads = senseReads ?? invocation.senseReads
        invocation.handsBack = handsBack || invocation.handsBack
        invocation.botAncestry.formUnion(botAncestry)
        return invocation
    }
}

extension LLMCall {
    func with<Value>(_ path: WritableKeyPath<LLMCall, Value>, _ value: Value) -> LLMCall {
        var call = self
        call[keyPath: path] = value
        return call
    }
}

extension Turn {
    var requestedServiceTier: String? {
        get { self[RequestedServiceTierPart.self] }
        set { self[RequestedServiceTierPart.self] = newValue }
    }

    func admitting(model: String?? = nil, provider: String?? = nil,
        reasoningEffort: String?? = nil, serviceTier: String?? = nil) -> Turn {
        guard let model = model ?? admission?.model,
              let provider = provider ?? admission?.provider else { return with(\.admission, nil) }
        return with(\.admission, ModelAdmission(provider: provider, model: model,
            reasoningEffort: reasoningEffort ?? admission?.reasoningEffort,
            serviceTier: serviceTier ?? admission?.serviceTier))
    }
    public var resumingCheckpoint: TurnCheckpoint? {
        get { self[ResumingCheckpointPart.self] }
        set { self[ResumingCheckpointPart.self] = newValue }
    }
    public var invocationID: String? {
        get { self[InvocationIDPart.self] }
        set { self[InvocationIDPart.self] = newValue }
    }
    public var standingBot: BotDefinition? {
        get { self[StandingBotPart.self] }
        set { self[StandingBotPart.self] = newValue }
    }
    public var botContract: BotChatContract? {
        get { self[BotContractPart.self] }
        set { self[BotContractPart.self] = newValue }
    }
    public var lineInstructions: String? {
        get { self[LineInstructionsPart.self] }
        set { self[LineInstructionsPart.self] = newValue }
    }
    var lineBirth: (line: String, from: AgentJob.Birth)? {
        get { self[LineBirthPart.self] }
        set { self[LineBirthPart.self] = newValue }
    }
    var lineAnswer: String? {
        get { self[LineAnswerPart.self] }
        set { self[LineAnswerPart.self] = newValue }
    }
    var observation: ToolLoopTraceObservation? {
        get { self[ObservationPart.self] }
        set { self[ObservationPart.self] = newValue }
    }
    public var queryUserMessage: String? {
        get { self[QueryUserMessagePart.self] }
        set { self[QueryUserMessagePart.self] = newValue }
    }
    public var admissionToken: UUID? {
        get { self[AdmissionTokenPart.self] }
        set { self[AdmissionTokenPart.self] = newValue }
    }
}
