import DeskCore
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AppDoorReentry.swift` | Gated app re-entry port |

public struct AppDoorReentry: Sendable {
    public typealias Perform = @Sendable (String?, [String: JSONValue], Turn, ChatToolInvocation) async throws -> JSONValue
    public var perform: Perform
    public typealias Validate = @Sendable (String, [String: JSONValue], Turn, ChatToolInvocation) async -> JSONValue?
    public var validate: Validate
    public init(perform: @escaping Perform, validate: @escaping Validate) {
        self.perform = perform
        self.validate = validate
    }

    package static func call(_ name: String, input: [String: JSONValue], surface: String, turn: Turn,
        invocation: ChatToolInvocation, tools: any ToolDispatchClient) async throws -> JSONValue {
        let turn = turn.with(\.offeredTools, (turn.offeredTools ?? []).union([name]))
        let ran = ToolNameAliases.ranCall(name, input: input)
        let spoken = (name == "app" ? input["action"]?.stringValue : nil).map { "app " + $0 } ?? name
        var notice: (@Sendable (String) async -> Void)?
        if let show = turn.notices { notice = { text in await show("call.stalled", text) } }
        let heard = notice
        do {
            return try await CallBound.run(name: spoken, declared: CallBound.declaredSeconds(input: ran.input),
                deadlines: invocation.deadlines, enclosing: turn.enclosingCall, notice: heard) { (deadlines: OperationDeadlines, call: TurnDeadline?) -> JSONValue in
                try await tools.dispatch(tool: name, input: input, surface: surface, turn: turn.with(\.enclosingCall, call),
                    invocation: invocation.with(\.deadlines, deadlines))
            }
        } catch {
            guard let receipt = AppToolExecutor.endedDispatch(error, name: spoken, tool: name, input: input) else { throw error }
            return receipt
        }
    }
}
