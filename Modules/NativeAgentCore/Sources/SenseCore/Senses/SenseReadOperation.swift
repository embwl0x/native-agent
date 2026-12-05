import NativeAgentCore
import PersistenceCore
// Blueprint: | `SenseReadOperation.swift` | Sense request, action context, read options and operation lifetime |

public enum SenseRequest: Sendable, Equatable {
    case read(address: String?)
    /// Only a verb invoked in the agent's turn may produce door requests; senses cannot act independently.
    case act(verb: String, address: String, args: JSONValue)
    case watch
    /// View and part-wake handling grants no door action authority.
    case event(JSONValue, revision: String? = nil)
}

public enum SenseActionContext {
    public typealias Perform = @Sendable (_ verb: String, _ address: String, _ args: JSONValue) async throws -> JSONValue
}

public struct SenseReadOptions: Sendable {
    public var raw = false
    public var verifyingActCorner: SenseCorner?
    public init(raw: Bool = false, verifyingActCorner: SenseCorner? = nil) {
        self.raw = raw; self.verifyingActCorner = verifyingActCorner
    }
}

/// One read or watch operation, captured by its source and asynchronous callbacks.
/// A passive owner has no turn and no action callback; it never inherits either.
public struct SenseReadOperation: Sendable {
    public var turn: Turn?
    public var options: SenseReadOptions
    public var appCapture: SenseAppReadCapture?
    public var senseReads: SenseTurnReads?
    public var readContent: OwnedProgramRunner.ReadContent?
    public var perform: SenseActionContext.Perform?
    public var passive: Bool
    public var deadline: ContinuousClock.Instant?
    public init(turn: Turn?, options: SenseReadOptions = .init(), appCapture: SenseAppReadCapture? = nil,
                senseReads: SenseTurnReads? = nil, readContent: OwnedProgramRunner.ReadContent? = nil,
                perform: SenseActionContext.Perform? = nil, passive: Bool = false, deadline: ContinuousClock.Instant? = nil) {
        self.turn = turn; self.options = options; self.appCapture = appCapture; self.senseReads = senseReads
        self.readContent = readContent; self.perform = perform; self.passive = passive; self.deadline = deadline
    }
    public func observing() -> SenseReadOperation {
        var operation = self
        operation.turn = nil; operation.perform = nil; operation.passive = true
        operation.options.verifyingActCorner = nil
        operation.appCapture = nil; operation.senseReads = nil; operation.readContent = nil; operation.deadline = nil
        return operation
    }
}
