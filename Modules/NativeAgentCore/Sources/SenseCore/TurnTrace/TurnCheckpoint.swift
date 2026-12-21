import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `TurnCheckpoint.swift` | Persisted checkpoint and turn identity for interrupted work |

public struct TurnCheckpoint: Codable, Sendable, Equatable {
    private static let stateDirectoryLock = Mutex(())

    public struct HiddenInput: Codable, Sendable, Equatable {
        public var persona: String?
        public let origin: JSONValue?
        public var attribution: MessageAttribution?
        public let attachments: [MultimodalAttachment]
        public let completion: JSONValue?
        public let queryUserMessage: String?
        public let threadKind: ChatThreadKind?
        public let ownedSessionID: String?
        public let questionRunID: String?
        public let verifiedSessionID: String?

        public init(origin: JSONValue?, attachments: [MultimodalAttachment], completion: JSONValue?,
                    queryUserMessage: String?, threadKind: ChatThreadKind?, ownedSessionID: String?,
                    questionRunID: String?, verifiedSessionID: String?, attribution: MessageAttribution? = nil) {
            self.attribution = attribution
            self.origin = origin; self.attachments = attachments; self.completion = completion
            self.queryUserMessage = queryUserMessage; self.threadKind = threadKind; self.ownedSessionID = ownedSessionID
            self.questionRunID = questionRunID; self.verifiedSessionID = verifiedSessionID
        }
    }

    public struct ReplyChoice: Codable, Sendable, Equatable {
        public let path: String
        public var fromTurnImage: Bool

        package init(path: String, fromTurnImage: Bool) {
            self.path = path
            self.fromTurnImage = fromTurnImage
        }

        public init(from decoder: any Decoder) throws {
            if let path = try? decoder.singleValueContainer().decode(String.self) {
                self.init(path: path, fromTurnImage: false)
                return
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            self.init(path: try fields.decode(String.self, forKey: .path), fromTurnImage: try fields.decode(Bool.self, forKey: .fromTurnImage))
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
    public var modelAdmission: ModelAdmission?
    public var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
    public let capabilityProfile: String?
    public var peerSources: [String]?
    public var answeredPeers: [String]?
    public var replyChoices: [ReplyChoice]?
    public let commandSignatureVerified: Bool?
    public let declaredRemote: Bool?
    public let helperDefinition: JSONValue?
    public var hiddenInput: HiddenInput?
    public var replacementUserMessageID: String?
    public var replacementAssistantMessageID: String?
    public var careWakes: JSONValue?
    package var attentionBatchID: String?
    package var attentionDeliveries: Set<String>?
    public var keptProse = ""
    public var workingCommentaryCharacters = 0
    public var runningStep: Int?
    public var withdrawsUnstarted: Bool?
    public var deliveryPending = false
    public var log: [JSONValue]?

    package func admittedRoute(for turn: Turn) -> ModelAdmission? {
        guard turn.id == turnId, turn.run == runId else { return nil }
        return modelAdmission
    }

    package func canRetire(confirmingProse: Bool = false, savedReply: String? = nil) -> Bool {
        keptProse.isEmpty || confirmingProse || savedReply?.hasPrefix(keptProse) == true
    }

    package func attentionArrivals() throws -> [(id: String, runID: String, turnID: String, words: String)] {
        try (log ?? []).compactMap { entry in
            guard let arrival = entry.objectValue?["arrival"]?.objectValue, let value = arrival["attentionBatch"] else { return nil }
            guard let id = value.stringValue, !id.isEmpty, let run = arrival["run"]?.stringValue,
                  let turn = arrival["turn"]?.stringValue, let words = arrival["words"]?.stringValue else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (id, run, turn, words)
        }
    }

    package func attentionBatchIDs() throws -> Set<String> {
        let arrivals = Set(try attentionArrivals().map { $0.id })
        guard (attentionDeliveries ?? []).isSubset(of: arrivals) else { throw CocoaError(.fileReadCorruptFile) }
        return arrivals.union(attentionBatchID.map { [$0] } ?? [])
    }

    public var hasRedeliveryOwner: Bool {
        guard stoppedReason == nil, helperDefinition == nil,
              case .string(let surface)? = replyRoute["surface"] else { return false }
        return AgentBridgeCompletionRoute.Kind(surface: surface)?.hasRedeliveryOwner == true
    }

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
        try Self.stateDirectoryLock.withLock { _ in
            let path = try Self.path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            var record = self
            record.updatedAt = Date()
            try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(record), to: path)
        }
    }

    public static func read(dataRoot: URL, sessionId: String, turnId: String) throws -> Self? {
        let path = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        var record = try JSONDecoder().decode(Self.self, from: data)
        guard record.sessionId == sessionId, record.turnId == turnId else { throw CocoaError(.fileReadCorruptFile) }
        if try !DataRootLife.isCurrent(record.lifeID, in: dataRoot) { record.stoppedReason = DataRootLife.stoppedReason }
        return record
    }

    public static func turnIds(dataRoot: URL, sessionId: String) throws -> [String] {
        let directory = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: "checkpoint").deletingLastPathComponent()
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch let error as CocoaError where error.isFileAbsent { return [] }
        return files
            .filter { $0.lastPathComponent.hasPrefix("turn-") && $0.pathExtension == "json" }
            .map { String($0.deletingPathExtension().lastPathComponent.dropFirst(5)) }
    }

    static func pruneStateIfNoCheckpoints(dataRoot: URL, sessionId: String, prune: () throws -> Bool) throws -> Bool {
        try stateDirectoryLock.withLock { _ in
            guard try turnIds(dataRoot: dataRoot, sessionId: sessionId).isEmpty else { return false }
            return try prune()
        }
    }

    public func remove(dataRoot: URL) throws {
        if sessionId == Attention.stream, let current = try Self.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId) {
            guard current.runId == runId, try !Attention.requiresSettlement(current, dataRoot: dataRoot) else {
                throw PersistenceCoreError.ioFailure("The checkpoint still holds unsettled attention or changed run identity.")
            }
        }
        let path = try Self.path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        do { try FileManager.default.removeItem(at: path) }
        catch let error as CocoaError where error.isFileAbsent {}
        RepairOwed.settle(dataRoot, operation: AbandonedTurnReconciler.operation(sessionId: sessionId, turnId: turnId),
            evidence: .init(source: "chat/session_state", id: "retired:" + turnId))
    }

}
