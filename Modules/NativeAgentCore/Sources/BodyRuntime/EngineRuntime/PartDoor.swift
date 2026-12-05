import NativeAgentCore
import PersistenceCore
import SenseCore
import MacNerves
// Blueprint: | `PartDoor.swift` | Hold scoped execution through the admitted app door |

/// A native operation holds its turn and dependencies, including in callbacks it keeps.
public struct PartDoor: Sendable {
    public typealias Dispatch = AppActionExecution.Perform
    public let turn: Turn
    public let host: any OwnedProgramToolHost
    public let dispatch: Dispatch
    public let execution: AppActionExecution
    public var invocation: Parts.Invocation {
        let program = OwnedProgramExecution(turn: turn, surface: turn.envelope?.surface ?? "chat",
            deadlines: execution.deadlines, wake: execution.wake, options: .init(handsBack: execution.handsBack),
            readContent: execution.invocation.readContent, valueIdentity: execution.valueCall,
            deadline: execution.invocation.waitDeadline, onActivity: { execution.deadlines.progressed() })
        let openScreenWatch: (@Sendable (MacScreenWatch.Request, Bool) async throws -> MacScreenWatch)? = execution.openScreenWatch.map { open in
            { @Sendable request, hands in try await open(request, hands, turn) }
        }
        return Parts.Invocation(host: host, execution: program, arrived: execution.arrived,
            progressed: { execution.deadlines.progressed() }, openScreenWatch: openScreenWatch)
    }

    public func perform(_ tool: String, _ input: [String: JSONValue]) async throws -> JSONValue {
        try await dispatch(tool, input, turn, execution)
    }
}
