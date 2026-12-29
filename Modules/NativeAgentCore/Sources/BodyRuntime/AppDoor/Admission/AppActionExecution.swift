import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import MacNerves
import SenseCore
// Blueprint: | `AppActionExecution.swift` | Bound effects, execution context and notes |

public struct AppActionExecution: Sendable {
    public var invocation: ChatToolInvocation {
        get { turnWork.toolInvocation }
        set { turnWork.toolInvocation = newValue }
    }
    public var deadlines: OperationDeadlines {
        get { turnWork.deadlines }
        set { turnWork.deadlines = newValue }
    }
    public var turnWork: ChatTurnWork
    public var admitModel: (@Sendable (Turn?) async throws -> Turn)?
    public typealias Perform = @Sendable (String, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue
    public var perform: Perform?
    public var validate: (@Sendable (String, [String: JSONValue], Turn) async -> JSONValue?)?
    public var waitForInteraction: (@Sendable (InlineInteraction, String, [String: JSONValue], Turn) async -> JSONValue)? {
        get { invocation[HostInteractionWait.self] }
        set { invocation[HostInteractionWait.self] = newValue }
    }
    public var host: (any OwnedProgramToolHost)?
    public var openScreenWatch: (@Sendable (MacScreenWatch.Request, Bool, Turn) async throws -> MacScreenWatch)?
    public var undoReceipt: JSONValue?
    public var argumentPreflightOnly: Bool {
        get { invocation.argumentPreflightOnly }
        set { invocation.argumentPreflightOnly = newValue }
    }
    var notesSnapshot: DoorNotesSnapshot? {
        get { invocation[NotesSnapshotPart.self] }
        set { invocation[NotesSnapshotPart.self] = newValue }
    }
    public var handsBack: Bool {
        get { invocation.handsBack }
        set { invocation.handsBack = newValue }
    }
    public var wake: JSONValue? {
        get { invocation.wake }
        set { invocation.wake = newValue }
    }
    public var valueCall: (id: String, version: String)? {
        get { invocation.valueCall }
        set { invocation.valueCall = newValue }
    }
    public var valueReach: OwnedProgramExecution.ValueReach? {
        get { invocation.valueReach }
        set { invocation.valueReach = newValue }
    }
    public var arrived: (@Sendable () -> Parts.Arrival?)?
    public var admissionOnly = false
    public var authoredCall: (tool: String, perform: @Sendable () async throws -> JSONValue)?
    public var workspaceMacCall: Bool {
        get { invocation.insideWorkspace }
        set { invocation.insideWorkspace = newValue }
    }
    public var lookSource: String {
        get { invocation.frameSource }
        set { invocation.frameSource = newValue }
    }
    public var readingRaw: Bool {
        get { invocation.readingRaw }
        set { invocation.readingRaw = newValue }
    }
    public var verifyingActCorner: SenseCorner?
    public var senseAct = false
    public var retainBrowserRead: (@Sendable (BrowserVisibleCapture) -> Void)?
    var paneDesign: AppToolExecutor.HeldDesigns.Design?
    public var localImageSink: LocalToolImage.Sink? {
        get { invocation.imageSink }
        set { invocation.imageSink = newValue }
    }
    var anatomyScrub: (@Sendable () async -> OwnedProgramExecution.AnatomyScrub)?
    public init(turnWork: ChatTurnWork = .init()) {
        self.turnWork = turnWork
        self = receiving(turnWork.toolInvocation)
    }

    public var toolInvocation: ChatToolInvocation {
        var invocation = invocation
        invocation.programHost = host
        if let authoredCall { invocation.authoredCall = authoredCall }
        var held = self
        held.invocation[CallExecution.self] = nil
        invocation[CallExecution.self] = held
        return invocation
    }

    func receiving(_ invocation: ChatToolInvocation) -> Self {
        var execution = self
        execution.invocation = invocation
        execution.invocation[CallExecution.self] = nil
        if let host = invocation.programHost { execution.host = host }
        if let door = invocation.appDoor {
            if execution.perform == nil {
                execution.perform = { tool, input, turn, execution in
                    try await door.perform(tool, input, turn, execution.toolInvocation)
                }
            }
            execution.validate = { tool, input, turn in
                await door.validate(tool, input, turn, invocation)
            }
        }
        return execution
    }

    func programExecution(turn: Turn?, surface: String, preview: Bool = false) -> OwnedProgramExecution {
        var program = OwnedProgramExecution(turn: turn, surface: surface, deadlines: deadlines, preview: preview, wake: wake,
            options: .init(handsBack: handsBack), readContent: invocation.readContent,
            valueIdentity: valueCall, valueReach: valueReach, deadline: invocation.waitDeadline, onActivity: { deadlines.progressed() })
        program.anatomyScrub = anatomyScrub
        return program
    }

    func partInvocation(turn: Turn, surface: String, preview: Bool = false) -> Parts.Invocation {
        .init(host: host, execution: programExecution(turn: turn, surface: surface, preview: preview), arrived: arrived,
            progressed: { deadlines.progressed() },
            openScreenWatch: openScreenWatch.map { open in { @Sendable request, hands in try await open(request, hands, turn) } })
    }

    func senseOperation(turn: Turn?, perform: SenseActionContext.Perform? = nil) -> SenseReadOperation {
        var operation = invocation.senseRead ?? .init(turn: turn, appCapture: invocation.readCapture,
            senseReads: invocation.senseReads, readContent: invocation.readContent,
            passive: invocation.passiveObservation, deadline: invocation.waitDeadline)
        operation.turn = turn
        operation.options = .init(raw: readingRaw, verifyingActCorner: verifyingActCorner)
        operation.perform = perform
        return operation
    }

    public func macOperation(dataRoot: URL) -> MacOperationContext {
        invocation.macContext(dataRoot: dataRoot)
    }

    func serving(_ program: OwnedProgramExecution) -> Self {
        var execution = self
        execution.handsBack = program.options.handsBack
        execution.wake = program.wake
        execution.valueCall = program.valueIdentity
        execution.valueReach = program.valueReach
        execution.invocation.readContent = program.readContent
        if let scrub = program.anatomyScrub { execution.anatomyScrub = scrub }
        execution.invocation.waitDeadline = program.deadline
        execution.deadlines = program.deadlines
        return execution
    }
}

private enum NotesSnapshotPart: ToolInvocationPart { static let unset: DoorNotesSnapshot? = nil }
