import Foundation
// Blueprint: | `LLMCall.swift` | `LLMCall` carries call identity, request shape and session usage eligibility through `LLMClient` methods |

public struct LLMCall: Sendable {
    public enum MemoryPolicyScope: String, Sendable {
        case interpretation = "memory-interpretation"
        case promiseCapture = "memory-promise"
        case counted = "memory-counted"
    }

    public var turn: Turn? {
        didSet { standaloneAdmission = nil }
    }
    private var parts: [ObjectIdentifier: any Sendable] = [:]
    private var standaloneAdmission: ModelAdmission?
    public var lifetime = ProviderRequestLifetime()
    public var surface: String
    public var purpose: String
    public var session: String?
    public var cacheScope: String?
    public var conversationRequest = false
    package var recordsSessionUsage = false
    package var measured: (characters: Int, pictureTokens: Int)?
    package var replyPresentation: TurnPresentationModelCall.Reply?
    public var allowsSilentCompletion = false
    public var systemSegments: SystemPromptSegments?
    public var memoryPolicyScope: MemoryPolicyScope?
    public var currentUserIndex: Int?
    package var developerAfterUser = false
    public var sealedMessageCount: Int?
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
