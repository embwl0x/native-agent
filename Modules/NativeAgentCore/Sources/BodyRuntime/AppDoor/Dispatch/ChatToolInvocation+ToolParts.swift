import SenseCore
import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ChatToolInvocation+ToolParts.swift` | Typed invocation values for dispatcher, program and observation calls |

private enum AdmittedArgumentsInvocationPart: ToolInvocationPart { static let unset: (tool: String, input: [String: JSONValue])? = nil }
private enum AppDoorInvocationPart: ToolInvocationPart { static let unset: AppDoorReentry? = nil }
private enum SurfacedNosInvocationPart: ToolInvocationPart { static let unset: ChatToolDispatchTracer.SurfacedNos? = nil }
private enum PreparedContextInvocationPart: ToolInvocationPart { static let unset: ContextPreparedTurn? = nil }
private enum InternalReadInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum InsideWorkspaceInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum DryRunInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum ArgumentPreflightInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum LiveTargetInvocationPart: ToolInvocationPart { static let unset: AgentConversationLiveTarget? = nil }
private enum HelperDoorInvocationPart: ToolInvocationPart { static let unset: HelperContact.Door? = nil }
private enum ReturnsHistoryInvocationPart: ToolInvocationPart { static let unset: Bool = true }
private enum ConsumesAnswerInvocationPart: ToolInvocationPart { static let unset: Bool = true }
private enum HandsBackInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum ImageSinkInvocationPart: ToolInvocationPart { static let unset: LocalToolImage.Sink? = nil }
private enum MetadataOnlyInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum WaitDeadlineInvocationPart: ToolInvocationPart { static let unset: ContinuousClock.Instant? = nil }
private enum ObservationModeInvocationPart: ToolInvocationPart { static let unset: MacObservationMode = .interactive }
private enum FrameSourceInvocationPart: ToolInvocationPart { static let unset: String = "direct" }
private enum ReadingRawInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum ReadOccasionInvocationPart: ToolInvocationPart { static let unset: String? = nil }
private enum PassiveObservationInvocationPart: ToolInvocationPart { static let unset: Bool = false }
private enum ReadCaptureInvocationPart: ToolInvocationPart { static let unset: SenseAppReadCapture? = nil }
private enum ReadContentInvocationPart: ToolInvocationPart { static let unset: OwnedProgramRunner.ReadContent? = nil }
private enum WakeInvocationPart: ToolInvocationPart { static let unset: JSONValue? = nil }
private enum ProgramHostInvocationPart: ToolInvocationPart { static let unset: (any OwnedProgramToolHost)? = nil }
private enum ValueCallInvocationPart: ToolInvocationPart { static let unset: (id: String, version: String)? = nil }
private enum ValueReachInvocationPart: ToolInvocationPart { static let unset: OwnedProgramExecution.ValueReach? = nil }
private enum BotAncestryInvocationPart: ToolInvocationPart { static let unset: Set<UUID> = [] }
private enum DeskContinuationInvocationPart: ToolInvocationPart { static let unset: DeskContinuationTurn? = nil }
private enum AuthoredCallInvocationPart: ToolInvocationPart {
    static let unset: (tool: String, perform: @Sendable () async throws -> JSONValue)? = nil
}
private enum MacOperationInvocationPart: ToolInvocationPart { static let unset: MacOperationContext? = nil }
private enum SenseReadInvocationPart: ToolInvocationPart { static let unset: SenseReadOperation? = nil }
private enum SenseReadsInvocationPart: ToolInvocationPart { static let unset: SenseTurnReads? = nil }
private enum DeadlinesInvocationPart: ToolInvocationPart { static let unset: OperationDeadlines = OperationDeadlines() }

extension ChatToolInvocation {
    package var admittedArguments: (tool: String, input: [String: JSONValue])? {
        get { self[AdmittedArgumentsInvocationPart.self] }
        set { self[AdmittedArgumentsInvocationPart.self] = newValue }
    }
    package var appDoor: AppDoorReentry? {
        get { self[AppDoorInvocationPart.self] }
        set { self[AppDoorInvocationPart.self] = newValue }
    }
    var surfacedNos: ChatToolDispatchTracer.SurfacedNos? {
        get { self[SurfacedNosInvocationPart.self] }
        set { self[SurfacedNosInvocationPart.self] = newValue }
    }
    package var preparedContext: ContextPreparedTurn? {
        get { self[PreparedContextInvocationPart.self] }
        set { self[PreparedContextInvocationPart.self] = newValue }
    }
    package var internalRead: Bool {
        get { self[InternalReadInvocationPart.self] }
        set { self[InternalReadInvocationPart.self] = newValue }
    }
    package var insideWorkspace: Bool {
        get { self[InsideWorkspaceInvocationPart.self] }
        set { self[InsideWorkspaceInvocationPart.self] = newValue }
    }
    package var dryRun: Bool {
        get { self[DryRunInvocationPart.self] }
        set { self[DryRunInvocationPart.self] = newValue }
    }
    package var argumentPreflightOnly: Bool {
        get { self[ArgumentPreflightInvocationPart.self] }
        set { self[ArgumentPreflightInvocationPart.self] = newValue }
    }
    package var liveTarget: AgentConversationLiveTarget? {
        get { self[LiveTargetInvocationPart.self] }
        set { self[LiveTargetInvocationPart.self] = newValue }
    }
    package var helperDoor: HelperContact.Door? {
        get { self[HelperDoorInvocationPart.self] }
        set { self[HelperDoorInvocationPart.self] = newValue }
    }
    package var returnsHistory: Bool {
        get { self[ReturnsHistoryInvocationPart.self] }
        set { self[ReturnsHistoryInvocationPart.self] = newValue }
    }
    package var consumesAnswer: Bool {
        get { self[ConsumesAnswerInvocationPart.self] }
        set { self[ConsumesAnswerInvocationPart.self] = newValue }
    }
    package var handsBack: Bool {
        get { self[HandsBackInvocationPart.self] }
        set { self[HandsBackInvocationPart.self] = newValue }
    }
    package var imageSink: LocalToolImage.Sink? {
        get { self[ImageSinkInvocationPart.self] }
        set { self[ImageSinkInvocationPart.self] = newValue }
    }
    package var metadataOnly: Bool {
        get { self[MetadataOnlyInvocationPart.self] }
        set { self[MetadataOnlyInvocationPart.self] = newValue }
    }
    package var waitDeadline: ContinuousClock.Instant? {
        get { self[WaitDeadlineInvocationPart.self] }
        set { self[WaitDeadlineInvocationPart.self] = newValue }
    }
    package var observationMode: MacObservationMode {
        get { self[ObservationModeInvocationPart.self] }
        set { self[ObservationModeInvocationPart.self] = newValue }
    }
    package var frameSource: String {
        get { self[FrameSourceInvocationPart.self] }
        set { self[FrameSourceInvocationPart.self] = newValue }
    }
    package var readingRaw: Bool {
        get { self[ReadingRawInvocationPart.self] }
        set { self[ReadingRawInvocationPart.self] = newValue }
    }
    package var readOccasion: String? {
        get { self[ReadOccasionInvocationPart.self] }
        set { self[ReadOccasionInvocationPart.self] = newValue }
    }
    package var passiveObservation: Bool {
        get { self[PassiveObservationInvocationPart.self] }
        set { self[PassiveObservationInvocationPart.self] = newValue }
    }
    package var readCapture: SenseAppReadCapture? {
        get { self[ReadCaptureInvocationPart.self] }
        set { self[ReadCaptureInvocationPart.self] = newValue }
    }
    package var readContent: OwnedProgramRunner.ReadContent? {
        get { self[ReadContentInvocationPart.self] }
        set { self[ReadContentInvocationPart.self] = newValue }
    }
    package var wake: JSONValue? {
        get { self[WakeInvocationPart.self] }
        set { self[WakeInvocationPart.self] = newValue }
    }
    package var programHost: (any OwnedProgramToolHost)? {
        get { self[ProgramHostInvocationPart.self] }
        set { self[ProgramHostInvocationPart.self] = newValue }
    }
    package var valueCall: (id: String, version: String)? {
        get { self[ValueCallInvocationPart.self] }
        set { self[ValueCallInvocationPart.self] = newValue }
    }
    package var valueReach: OwnedProgramExecution.ValueReach? {
        get { self[ValueReachInvocationPart.self] }
        set { self[ValueReachInvocationPart.self] = newValue }
    }
    package var botAncestry: Set<UUID> {
        get { self[BotAncestryInvocationPart.self] }
        set { self[BotAncestryInvocationPart.self] = newValue }
    }
    package var deskContinuation: DeskContinuationTurn? {
        get { self[DeskContinuationInvocationPart.self] }
        set { self[DeskContinuationInvocationPart.self] = newValue }
    }
    package var authoredCall: (tool: String, perform: @Sendable () async throws -> JSONValue)? {
        get { self[AuthoredCallInvocationPart.self] }
        set { self[AuthoredCallInvocationPart.self] = newValue }
    }
    package var macOperation: MacOperationContext? {
        get { self[MacOperationInvocationPart.self] }
        set { self[MacOperationInvocationPart.self] = newValue }
    }
    package var senseRead: SenseReadOperation? {
        get { self[SenseReadInvocationPart.self] }
        set { self[SenseReadInvocationPart.self] = newValue }
    }
    package var senseReads: SenseTurnReads? {
        get { self[SenseReadsInvocationPart.self] }
        set { self[SenseReadsInvocationPart.self] = newValue }
    }
    package var deadlines: OperationDeadlines {
        get { self[DeadlinesInvocationPart.self] }
        set { self[DeadlinesInvocationPart.self] = newValue }
    }

    package var expired: Bool { waitDeadline.map { ContinuousClock.now >= $0 } ?? false }
    package var cancellationError: any Error { expired ? OperationWaitBudget.Exceeded() : CancellationError() }
    package func with<Value>(_ path: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
        var invocation = self
        invocation[keyPath: path] = value
        return invocation
    }

    package func macContext(dataRoot: URL) -> MacOperationContext {
        var context = macOperation ?? MacOperationContext(dataRoot: dataRoot)
        context.deadline = waitDeadline
        context.life = deadlines.innermostCall
        context.observationMode = observationMode
        context.frameSource = frameSource
        context.handsBack = handsBack
        context.appCapture = readCapture
        return context
    }

    package func serving(mac context: MacOperationContext) -> Self {
        var invocation = self
        invocation.macOperation = context
        invocation.waitDeadline = context.deadline
        invocation.observationMode = context.observationMode
        invocation.frameSource = context.frameSource
        invocation.handsBack = context.handsBack
        return invocation
    }

    package var conversation: AgentConversationContext {
        var context = AgentConversationContext()
        context.isInternalRead = internalRead
        context.dryRun = dryRun
        context.liveTarget = liveTarget
        context.helperDoor = helperDoor
        context.returnsHistory = returnsHistory
        context.consumesAnswer = consumesAnswer
        return context
    }

    package func serving(conversation: AgentConversationContext) -> Self {
        with(\.internalRead, conversation.isInternalRead).with(\.dryRun, conversation.dryRun)
            .with(\.liveTarget, conversation.liveTarget).with(\.helperDoor, conversation.helperDoor)
            .with(\.returnsHistory, conversation.returnsHistory).with(\.consumesAnswer, conversation.consumesAnswer)
    }

    package func senseOperation(turn: Turn) -> SenseReadOperation {
        var operation = senseRead ?? SenseReadOperation(turn: turn)
        operation.options.raw = readingRaw
        operation.appCapture = readCapture
        operation.senseReads = senseReads
        operation.readContent = readContent
        operation.passive = passiveObservation
        operation.deadline = waitDeadline
        return operation
    }

    package func serving(sense operation: SenseReadOperation) -> Self {
        with(\.senseRead, operation).with(\.readingRaw, operation.options.raw).with(\.readCapture, operation.appCapture)
            .with(\.senseReads, operation.senseReads).with(\.readContent, operation.readContent)
            .with(\.passiveObservation, operation.passive).with(\.waitDeadline, operation.deadline)
    }

    package func partInvocation(turn: Turn?, surface: String) -> Parts.Invocation {
        .init(host: programHost, execution: .init(turn: turn, surface: surface, deadlines: deadlines, wake: wake,
            options: .init(handsBack: handsBack), readContent: readContent, valueIdentity: valueCall, valueReach: valueReach, deadline: waitDeadline,
            onActivity: { deadlines.progressed() }), arrived: self[CallExecution.self]?.arrived,
            progressed: { deadlines.progressed() })
    }
}
