import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramExecution.swift` | Execution result, progress and receipt evidence for an authored program |

public struct OwnedProgramExecution: Sendable {
    package var capture: OwnedProgramRunner.Capture?
    public var toolInvocation: ChatToolInvocation?
    public var turn: Turn?
    public var surface: String
    public var input: JSONValue?
    public var preview: Bool
    public var wake: JSONValue?
    public var options: OwnedProgramRunOptions
    package typealias RecordRead = @Sendable ([String: JSONValue], JSONValue, JSONValue) -> [String: JSONValue]?
    package var homeRecord: (@Sendable (String) async throws -> (ScriptActionBinding, JSONValue)?)?
    package var beginScriptRead: (@Sendable (Turn) -> RecordRead)?
    public var readContent: OwnedProgramRunner.ReadContent?
    package struct AnatomyScrub: Sendable {
        package let text: @Sendable (String) -> String
        package let isCurrent: @Sendable () async -> Bool

        package init(text: @escaping @Sendable (String) -> String, isCurrent: @escaping @Sendable () async -> Bool) {
            self.text = text
            self.isCurrent = isCurrent
        }
    }
    package var anatomyScrub: (@Sendable () async -> AnatomyScrub)?
    public var dependencySnapshot: (id: String, version: String, shapes: JSONValue)?
    public var valueIdentity: (id: String, version: String)?
    public struct ValueReach: Sendable {
        public let id: String
        public let actions: Set<String>
        public let capabilities: CapabilitySet
        public init(id: String, actions: Set<String>, capabilities: CapabilitySet) {
            self.id = id; self.actions = actions; self.capabilities = capabilities
        }
    }
    public var valueReach: ValueReach?
    package var answerRoom: Int?
    public var deadline: ContinuousClock.Instant?
    public var deadlines: OperationDeadlines
    public var onActivity: (@Sendable () -> Void)?
    public init(turn: Turn?, surface: String, deadlines: OperationDeadlines, input: JSONValue? = nil, preview: Bool = false, wake: JSONValue? = nil,
                options: OwnedProgramRunOptions = .init(), readContent: OwnedProgramRunner.ReadContent? = nil,
                dependencySnapshot: (id: String, version: String, shapes: JSONValue)? = nil,
                valueIdentity: (id: String, version: String)? = nil, valueReach: ValueReach? = nil, deadline: ContinuousClock.Instant? = nil,
                onActivity: (@Sendable () -> Void)? = nil) {
        self.turn = turn; self.surface = surface; self.input = input; self.preview = preview; self.wake = wake; self.options = options
        self.readContent = readContent; self.dependencySnapshot = dependencySnapshot; self.valueIdentity = valueIdentity;
        self.valueReach = valueReach
            self.deadline = deadline; self.onActivity = onActivity
        self.deadlines = deadlines
    }
}
