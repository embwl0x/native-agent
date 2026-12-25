import Foundation
import NativeAgentCore
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import PersistenceCore
import DeskCore
// Blueprint: | `NativeAgentEngine+Tools.swift` | Construct and serve scoped engine app doors; what the body asks through one with no turn behind it is marked as its own doing |

extension NativeAgentEngine {
    nonisolated func callReadPart(id: String, input: JSONValue, actions: Set<String>, origin: String) async throws -> JSONValue {
        let root = dataRoot
        return try await withPartDoor(envelope: .native(origin)) { door in
            switch await Parts(root: root).call(id: id, input: input,
                within: .init(actions: actions, capabilities: [.appDataRead]), invocation: door.invocation, as: JSONValue.self) {
            case .success(let value): return value
            case .failure(let error): throw error
            }
        }
    }

    public nonisolated func readSense(tool: String, input: [String: JSONValue], turn parent: Turn?,
        operation: ExistingCornerReadOperation, admissionOnly: Bool) async throws -> JSONValue {
        let turn = parent ?? Turn(dataRoot: dataRoot).with(\.envelope, .native("sense:read"))
        let surface = TurnEnvelope.current(turn: turn, surface: "chat").surface
        let profile = surface == "chat" ? NativeAgentAppChatSurfaceProfile.mac
            : NativeAgentAppChatSurfaceProfile(rawValue: surface)
        let sessionID = turn.verifiedSessionID
        let filer = sessionID != nil && profile != .background ? NativeAgentChatApprovalFiler(dataRoot: dataRoot) : nil
        var invocation = ChatToolInvocation()
        invocation.metadataOnly = operation.metadataOnly
        invocation.readingRaw = operation.readingRaw
        invocation.frameSource = operation.lookSource
        invocation.passiveObservation = operation.passiveObservation || operation.sense.passive
        invocation.waitDeadline = operation.sense.deadline
        invocation.readCapture = operation.sense.appCapture
        invocation.readContent = operation.sense.readContent
        invocation.senseReads = operation.sense.senseReads
        invocation.senseRead = operation.sense
        let work = ChatTurnWork(admissionOnly: admissionOnly, toolInvocation: invocation)
        var execution = AppActionExecution(invocation: invocation, deadlines: invocation.deadlines, turnWork: work)
        execution.admissionOnly = admissionOnly
        let tools = toolDispatchClient(enforceAppAutonomy: false)
        let dispatcher = makeGatedToolDispatchClient(tools: tools, jobStore: agentJobs.store, fileAccess: turn.fileAccess ?? "read_only",
            approvalFiler: filer, dataRoot: dataRoot, verifiedSessionId: sessionID,
            work: work)
        return try await dispatcher.dispatch(tool: tool, input: input, surface: surface, turn: turn, invocation: execution.toolInvocation)
    }

    public nonisolated func withPartDoor<Value: Sendable>(envelope: TurnEnvelope,
        fileAccess: String = "auto", approvalFiler: (any ApprovalFiler)? = nil,
        approvedReplay: ApprovedChatToolReplay? = nil,
        turn parent: Turn? = nil, wake: JSONValue? = nil,
        continuation: DeskContinuationTurn? = nil,
        admitModel: (@Sendable (Turn?) async throws -> Turn)? = nil,
        execution suppliedExecution: AppActionExecution? = nil,
        traced: Bool = false,
        operation: @Sendable (PartDoor) async throws -> Value) async throws -> Value {
        let surface = envelope.surface
        let turn = (parent ?? Turn(dataRoot: dataRoot, session: Happening.stream).with(\.verifiedSessionID, Happening.stream))
            .with(\.envelope, envelope).with(\.fileAccess, fileAccess)
        let filer: any ApprovalFiler = approvalFiler ?? NativeAgentChatApprovalFiler(dataRoot: dataRoot)
        let tools = self.toolDispatchClient(enforceAppAutonomy: false)
        let perform: PartDoor.Dispatch = { name, arguments, turn, execution in
            let invocation = execution.toolInvocation
            let gated = makeGatedToolDispatchClient(tools: tools, jobStore: self.agentJobs.store, fileAccess: fileAccess,
                approvalFiler: filer, dataRoot: self.dataRoot, verifiedSessionId: turn.verifiedSessionID,
                approvedReplay: approvedReplay,
                tracePeerTurn: traced,
                work: .init(handsBack: execution.handsBack, admissionOnly: execution.admissionOnly, toolInvocation: invocation))
            return try await gated.dispatch(tool: name, input: arguments, surface: surface, turn: turn, invocation: invocation)
        }
        let invocation = ChatToolInvocation()
        var execution = suppliedExecution ?? AppActionExecution(invocation: invocation, deadlines: invocation.deadlines,
            turnWork: .init(toolInvocation: invocation))
        execution.perform = perform
        execution.wake = wake
        execution.invocation.deskContinuation = continuation
        execution.admitModel = admitModel
        let itself = parent == nil && envelope.agent == "self" ? envelope.workIdentity : nil
        let served = execution
        return try await TurnTraceContext.$automaticOrigin.withValue(itself ?? TurnTraceContext.automaticOrigin) {
            try await tools.withAuthoredProgramHost(surface: surface, turn: turn, execution: served) { turn, execution in
                guard let host = execution.host else { throw PartError.invalid("The part door has no host.") }
                return try await operation(PartDoor(turn: turn, host: host, dispatch: perform, execution: execution))
            }
        }
    }
}
