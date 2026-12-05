import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnCheckpoint.swift` | Persisted checkpoint, turn identity and terminal trace for interrupted work |

public struct TurnCheckpoint: Codable, Sendable, Equatable {
    /// A declared hidden arrival has no user transcript row. Its input stays with this checkpoint alone.
    public struct HiddenInput: Codable, Sendable, Equatable {
        public var persona: String?
        public let origin: JSONValue?
        public let attachments: [MultimodalAttachment]
        public let completion: JSONValue?
        public let queryUserMessage: String?
        public let threadKind: ChatThreadKind?
        public let ownedSessionID: String?
        public let questionRunID: String?
        public let verifiedSessionID: String?

        public init(origin: JSONValue?, attachments: [MultimodalAttachment], completion: JSONValue?,
                    queryUserMessage: String?, threadKind: ChatThreadKind?, ownedSessionID: String?,
                    questionRunID: String?, verifiedSessionID: String?) {
            self.origin = origin; self.attachments = attachments; self.completion = completion
            self.queryUserMessage = queryUserMessage; self.threadKind = threadKind; self.ownedSessionID = ownedSessionID
            self.questionRunID = questionRunID; self.verifiedSessionID = verifiedSessionID
        }
    }

    public let runId: String
    public var lifeID: String?
    public var stoppedReason: String?
    public let turnId: String
    public let sessionId: String
    public let surface: String
    public let userMessage: String
    public let acceptedAt: Date
    public var updatedAt = Date()
    public let envelope: [String: JSONValue]
    public let replyRoute: [String: JSONValue]
    public let fileAccess: String
    public var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
    public let capabilityProfile: String?
    public var peerSources: [String]?
    public var answeredPeers: [String]?
    /// What the agent attached to this reply with `reply.attach`, in order: a resume chooses them again, each behind the attachment fence once more.
    public var replyChoices: [String]?
    public let commandSignatureVerified: Bool?
    public let declaredRemote: Bool?
    public let helperDefinition: JSONValue?
    public var hiddenInput: HiddenInput?
    public var keptProse = ""
    public var workingCommentaryCharacters = 0
    /// Persisted sentinel: 1 while a call awaits its receipt, nil otherwise; never a step index.
    public var runningStep: Int?
    public var withdrawsUnstarted: Bool?
    public var deliveryPending = false
    /// Input events and started-effect identities. Relaunch reruns `step` to reconstruct state and effects; returned effect bodies are not stored.
    public var log: [JSONValue]?

    public var hasRedeliveryOwner: Bool {
        guard stoppedReason == nil, helperDefinition == nil,
              case .string(let surface)? = replyRoute["surface"] else { return false }
        return AgentBridgeCompletionRoute.Kind(surface: surface)?.hasRedeliveryOwner == true
    }

    /// Retain replies until a capable door acknowledges delivery; absent delivery support must not create an obligation that can never settle.
    public func owedDelivery(status: String) -> (key: String, to: String)? {
        guard hasRedeliveryOwner, status == "completed" || status == "waiting",
              case .string(let surface)? = replyRoute["surface"],
              AgentBridgeCompletionRoute.Kind(surface: surface)?.acceptsDurably == true else { return nil }
        let at = ["destinationId", "sourceKey", "threadId"].compactMap { key -> String? in
            if case .string(let value)? = replyRoute[key] { value } else { nil }
        }
        return ("deliver:" + surface, ([surface] + at).joined(separator: ":"))
    }

    public init(runId: String, turnId: String, sessionId: String, surface: String, userMessage: String,
                envelope: [String: JSONValue], replyRoute: [String: JSONValue], fileAccess: String,
                capabilityProfile: String?, peerSources: [String]?, commandSignatureVerified: Bool?,
                declaredRemote: Bool?, helperDefinition: JSONValue?, lifeID: String? = nil) {
        self.lifeID = lifeID
        self.runId = runId; self.turnId = turnId; self.sessionId = sessionId; self.surface = surface
        self.userMessage = userMessage; self.acceptedAt = Date()
        self.envelope = envelope; self.replyRoute = replyRoute; self.fileAccess = fileAccess
        self.capabilityProfile = capabilityProfile; self.peerSources = peerSources
        self.commandSignatureVerified = commandSignatureVerified; self.declaredRemote = declaredRemote
        self.helperDefinition = helperDefinition
    }

    public static func path(dataRoot: URL, sessionId: String, turnId: String) throws -> URL {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionId) == sessionId,
              NativeAgentChatSessionID.normalizedPathComponent(turnId) == turnId else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return dataRoot.appendingPathComponent("chat/session_state/\(sessionId)/turn-\(turnId).json")
    }

    public func write(dataRoot: URL) throws {
        let path = try Self.path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        var record = self
        record.updatedAt = Date()
        try SwiftNativePersistenceCore.writeDataAtomicDurable(JSONEncoder().encode(record), to: path)
    }

    public static func read(dataRoot: URL, sessionId: String, turnId: String) throws -> Self? {
        let path = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        var record = try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
        guard record.sessionId == sessionId, record.turnId == turnId else { throw CocoaError(.fileReadCorruptFile) }
        if try !DataRootLife.isCurrent(record.lifeID, in: dataRoot) { record.stoppedReason = DataRootLife.stoppedReason }
        return record
    }

    public static func turnIds(dataRoot: URL, sessionId: String) throws -> [String] {
        let directory = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: "checkpoint").deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("turn-") && $0.pathExtension == "json" }
            .map { String($0.deletingPathExtension().lastPathComponent.dropFirst(5)) }
    }

    public func remove(dataRoot: URL) throws {
        let path = try Self.path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }

}
