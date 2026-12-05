import Foundation
// Blueprint: | `LLMCall.swift` | `LLMCall`: explicit call identity and request shape shared by all `LLMClient` methods |

public struct LLMCall: Sendable {
    public enum MemoryPolicyScope: String, Sendable {
        case interpretation = "memory-interpretation"
        case promiseCapture = "memory-promise"
        case recallJudge = "recall-judge"
    }

    public var turn: Turn? {
        didSet { standaloneAdmission = nil }
    }
    private var parts: [ObjectIdentifier: any Sendable] = [:]
    /// A standalone call owns its route; a turn call keeps the route only on the turn.
    private var standaloneAdmission: ModelAdmission?
    public var lifetime = ProviderRequestLifetime()
    public var surface: String
    public var purpose: String
    /// The provider's conversation/cache scope; it can differ from the turn's verified session.
    public var session: String?
    /// Only the conversation's own requests calibrate its context; secondary calls stay unmeasured.
    public var conversationRequest = false
    /// A clean provider terminal may complete this request without answer text or calls.
    public var allowsSilentCompletion = false
    public var requestPlan: Data?
    /// Stable/dynamic split of the system prompt; a caching layout, never content.
    public var systemSegments: SystemPromptSegments?
    public var memoryPolicyScope: MemoryPolicyScope?
    public var currentUserIndex: Int?
    /// A real generation for an explicit preview: nothing learns from it.
    public var preview = false
    public var traceDataRoot: URL?

    public init(turn: Turn?, surface: String, purpose: String, session: String? = nil) {
        self.turn = turn
        self.surface = surface
        self.purpose = purpose
        self.session = session ?? turn?.session
    }

    public var admission: ModelAdmission? {
        get { if let turn { return turn.admission }; return standaloneAdmission }
        set { if turn != nil { turn?.admission = newValue } else { standaloneAdmission = newValue } }
    }

    public subscript<Part: LLMCallPart>(_ part: Part.Type) -> Part.Value {
        get { parts[ObjectIdentifier(part)] as? Part.Value ?? Part.unset }
        set { parts[ObjectIdentifier(part)] = newValue }
    }
}

public protocol LLMCallPart {
    associatedtype Value: Sendable
    static var unset: Value { get }
}
