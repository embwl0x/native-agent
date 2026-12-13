import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `Turn.swift` | `Turn`: one identity handed to everything serving it; `TurnPart` keys each owner's state |

public struct Turn: Sendable {
    public let id: String
    public var run: String
    public var session: String?
    public let dataRoot: URL
    package let startedAt: Date
    private var parts: [ObjectIdentifier: any Sendable] = [:]

    public init(root: URL, id: String = Turn.mintID(), run: String = UUID().uuidString, session: String? = nil) {
        self.dataRoot = root
        self.id = id
        self.run = run
        self.session = session
        self.startedAt = Date()
        self[SeenAgentExchanges.self] = SeenAgentExchanges()
        self[TurnPresentationModelCall.InFlight.self] = .init()
    }

    public static func mintID() -> String { UUID().uuidString.lowercased() }

    public subscript<Part: TurnPart>(_ part: Part.Type) -> Part.Value {
        get { parts[ObjectIdentifier(part)] as? Part.Value ?? Part.unset }
        set { parts[ObjectIdentifier(part)] = newValue }
    }

    public func with<Value>(_ path: WritableKeyPath<Turn, Value>, _ value: Value) -> Turn {
        var turn = self
        turn[keyPath: path] = value
        return turn
    }

    public func derived(id: String = Turn.mintID(), run: String? = nil) -> Turn {
        if id == self.id { return with(\.run, run ?? self.run) }
        var turn = Turn(root: dataRoot, id: id, run: run ?? self.run, session: session)
        turn.parts.merge(parts) { current, _ in current }
        return turn
    }
}

public protocol TurnPart {
    associatedtype Value: Sendable
    static var unset: Value { get }
}

private final class SeenAgentExchanges: TurnPart, Sendable {
    static let unset: SeenAgentExchanges? = nil
    struct Evidence {
        var seen: Set<String> = []
        var timing: [String: Set<String>] = [:]
    }
    let evidence = Mutex(Evidence())
}

extension Turn {
    package var seenAgentExchanges: Set<String> {
        self[SeenAgentExchanges.self]?.evidence.withLock { $0.seen } ?? []
    }

    package func rememberAgentExchangeTiming(_ times: [String], ids: [String]) {
        self[SeenAgentExchanges.self]?.evidence.withLock { evidence in
            for (time, id) in zip(times, ids) { evidence.timing[time, default: []].insert(id) }
        }
    }

    package func seeAgentExchanges(_ ids: [String], timing: [String]) {
        self[SeenAgentExchanges.self]?.evidence.withLock { evidence in
            evidence.seen.formUnion(ids)
            for time in timing {
                if let ids = evidence.timing[time], ids.count == 1 { evidence.seen.formUnion(ids) }
            }
        }
    }
}

package enum DoorPreview: TurnPart, Sendable {
    case request
    case program(String)
    package static let unset: DoorPreview? = nil
}

extension Turn {
    package var doorPreview: DoorPreview? {
        get { self[DoorPreview.self] }
        set { self[DoorPreview.self] = newValue }
    }
}

public enum FacePresentationPart: TurnPart {
    public static let unset: UUID? = nil
}

public struct ModelAdmission: Codable, Sendable, Equatable {
    public struct Capabilities: Sendable, Equatable {
        public let contextLength: Int
        public let takesImages: Bool
        public let takesTools: Bool
        public let thinkingLevels: [String]?
        public init(contextLength: Int, takesImages: Bool, takesTools: Bool, thinkingLevels: [String]?) {
            self.contextLength = contextLength
            self.takesImages = takesImages
            self.takesTools = takesTools
            self.thinkingLevels = thinkingLevels
        }
    }

    public let provider: String
    public let model: String
    public let reasoningEffort: String?
    public let serviceTier: String?
    public var capabilities: Capabilities? = nil
    public init(provider: String, model: String, reasoningEffort: String? = nil, serviceTier: String? = nil) {
        self.provider = provider
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
    }

    private enum CodingKeys: String, CodingKey { case provider, model, reasoningEffort, serviceTier }

    public static func == (lhs: ModelAdmission, rhs: ModelAdmission) -> Bool {
        lhs.provider == rhs.provider && lhs.model == rhs.model
            && lhs.reasoningEffort == rhs.reasoningEffort && lhs.serviceTier == rhs.serviceTier
    }
}

private enum ClientPart: TurnPart { static let unset: (any LLMClient)? = nil }
private enum TokenBudgetPart: TurnPart { static let unset: TurnTokenBudget? = nil }
private enum OfferedToolsPart: TurnPart { static let unset: Set<String>? = nil }
private enum AdmissionPart: TurnPart { static let unset: ModelAdmission? = nil }
private enum VerifiedSessionPart: TurnPart { static let unset: String? = nil }
private enum ToolActPart: TurnPart { static let unset: String? = nil }
private enum FileAccessPart: TurnPart { static let unset = ICloudChatFileAccessPolicy.Ceiling() }

extension Turn {
    public var fileAccess: String? {
        get { fileAccessCeiling.mode }
        set { fileAccessCeiling = .init(newValue) }
    }
    public var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling {
        get { self[FileAccessPart.self] }
        set { self[FileAccessPart.self] = self[FileAccessPart.self].intersecting(newValue) }
    }
    public var act: String? {
        get { self[ToolActPart.self] }
        set { self[ToolActPart.self] = newValue }
    }
    public var client: (any LLMClient)? {
        get { self[ClientPart.self] }
        set { self[ClientPart.self] = newValue }
    }
    public var tokenBudget: TurnTokenBudget? {
        get { self[TokenBudgetPart.self] }
        set { self[TokenBudgetPart.self] = newValue }
    }
    public var offeredTools: Set<String>? {
        get { self[OfferedToolsPart.self] }
        set { self[OfferedToolsPart.self] = newValue }
    }
    public var admission: ModelAdmission? {
        get { self[AdmissionPart.self] }
        set { self[AdmissionPart.self] = newValue }
    }
    public var verifiedSessionID: String? {
        get { self[VerifiedSessionPart.self] }
        set { self[VerifiedSessionPart.self] = newValue }
    }
    public var windowDriver: PersonOnlyWindows.Driver? {
        (verifiedSessionID ?? session).map { PersonOnlyWindows.Driver(session: $0, turn: id) }
    }
}
