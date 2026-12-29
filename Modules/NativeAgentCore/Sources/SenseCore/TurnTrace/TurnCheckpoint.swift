import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `TurnCheckpoint.swift` | Persisted checkpoint and turn identity for interrupted work; which turns have one is read from disk once in a life and kept by every write, removal and setting aside |

public struct TurnCheckpoint: Codable, Sendable, Equatable {
    private struct Standing: Sendable {
        var turns: [String: Set<String>] = [:]
        var unread: [String: any Error] = [:]
    }

    private static let standing = Mutex<[String: Standing]>([:])

    struct Damaged: LocalizedError {
        let errorDescription: String?
    }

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
        public let inHand: InHand?
        public let fresh: Bool?

        public init(origin: JSONValue?, attachments: [MultimodalAttachment], completion: JSONValue?,
                    queryUserMessage: String?, threadKind: ChatThreadKind?, ownedSessionID: String?,
                    questionRunID: String?, verifiedSessionID: String?, attribution: MessageAttribution? = nil, inHand: InHand? = nil,
                    fresh: Bool? = nil) {
            self.attribution = attribution
            self.origin = origin; self.attachments = attachments; self.completion = completion
            self.queryUserMessage = queryUserMessage; self.threadKind = threadKind; self.ownedSessionID = ownedSessionID
            self.questionRunID = questionRunID; self.verifiedSessionID = verifiedSessionID
            self.inHand = inHand; self.fresh = fresh
        }
    }

    public struct ReplyChoice: Codable, Sendable, Equatable {
        public let path: String
        public var fromTurnImage: Bool
        public let wordsBefore: Int?
        public package(set) var shape: ThingShape?
        package var made: Made?

        package typealias Made = MadeVersion

        package init(path: String, fromTurnImage: Bool, wordsBefore: Int? = nil, shape: ThingShape? = nil, made: Made? = nil) {
            self.path = path
            self.fromTurnImage = fromTurnImage
            self.wordsBefore = wordsBefore
            self.shape = shape
            self.made = made
        }

        public init(from decoder: any Decoder) throws {
            if let path = try? decoder.singleValueContainer().decode(String.self) {
                self.init(path: path, fromTurnImage: false)
                return
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            self.init(path: try fields.decode(String.self, forKey: .path), fromTurnImage: try fields.decode(Bool.self, forKey: .fromTurnImage),
                      wordsBefore: try fields.decodeIfPresent(Int.self, forKey: .wordsBefore),
                      shape: try fields.decodeIfPresent(ThingShape.self, forKey: .shape),
                      made: try fields.decodeIfPresent(Made.self, forKey: .made))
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
    public var modelSurface: String?
    public var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
    public let capabilityProfile: String?
    public var peerSources: [String]?
    public var answeredPeers: [String]?
    package var answeringCards: [String: String]?
    public var replyChoices: [ReplyChoice]?
    public let commandSignatureVerified: Bool?
    public let declaredRemote: Bool?
    public let helperDefinition: JSONValue?
    public var hiddenInput: HiddenInput?
    public var replacementUserMessageID: String?
    public var replacementAssistantMessageID: String?
    public var careWakes: JSONValue?
    package var careNumbers: [UUID: [UUID]]?
    package var ownWork: Bool?
    package var attentionBatchID: String?
    package var outstandingJobs: Set<String>?
    package var pendingMessageRuns: Set<String>?
    package var messagesConfirmedAt: Date?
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

    package func arrivalTurns(among runs: Set<String>? = nil) -> Set<String> {
        Set((log ?? []).compactMap { entry -> String? in
            guard let arrival = entry.objectValue?["arrival"]?.objectValue, let run = arrival["run"]?.stringValue,
                  runs?.contains(run) != false, arrival["attentionBatch"] == nil else { return nil }
            return arrival["turn"]?.stringValue
        })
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
        try Self.standing.withLock { standing in
            let path = try Self.path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            var record = self
            record.updatedAt = Date()
            do { try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(record), to: path) } catch {
                standing[Self.key(dataRoot)] = nil
                throw error
            }
            standing[Self.key(dataRoot)]?.turns[sessionId, default: []].insert(turnId)
        }
    }

    public static func read(dataRoot: URL, sessionId: String, turnId: String) throws -> Self? {
        let path = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        var record: Self
        do { record = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw Damaged(errorDescription: error.localizedDescription) }
        guard record.sessionId == sessionId, record.turnId == turnId else {
            throw Damaged(errorDescription: "It holds another turn's identity.")
        }
        if try !DataRootLife.isCurrent(record.lifeID, in: dataRoot) { record.stoppedReason = DataRootLife.stoppedReason }
        return record
    }

    public static func turnIds(dataRoot: URL, sessionId: String) throws -> [String] {
        _ = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: "checkpoint")
        return try standing.withLock { standing in
            let read = try Self.read(dataRoot, &standing)
            if let error = read.unread[sessionId] { throw error }
            return read.turns[sessionId]?.sorted() ?? []
        }
    }

    package static func unfinished(dataRoot: URL) throws -> (turns: [(sessionId: String, turnId: String)], unread: [String: any Error]) {
        let read = try standing.withLock { try Self.read(dataRoot, &$0) }
        return (read.turns.sorted { $0.key < $1.key }.flatMap { session, turns in turns.sorted().map { (sessionId: session, turnId: $0) } }, read.unread)
    }

    private static func key(_ dataRoot: URL) -> String { dataRoot.resolvingSymlinksInPath().standardizedFileURL.path }

    private static func read(_ dataRoot: URL, _ standing: inout [String: Standing]) throws -> Standing {
        let key = key(dataRoot)
        if let known = standing[key], known.unread.isEmpty { return known }
        let folder = dataRoot.appendingPathComponent("chat/session_state").path
        var read = Standing()
        let sessions: [String]
        do { sessions = try FileManager.default.contentsOfDirectory(atPath: folder) }
        catch let error as CocoaError where error.isFileAbsent { sessions = [] }
        for session in sessions where NativeAgentChatSessionID.normalizedPathComponent(session) == session {
            do {
                var info = stat()
                guard unsafe lstat(folder + "/" + session, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                let turns = try FileManager.default.contentsOfDirectory(atPath: folder + "/" + session)
                    .filter { $0.hasPrefix("turn-") && $0.hasSuffix(".json") }.map { String($0.dropFirst(5).dropLast(5)) }
                if !turns.isEmpty { read.turns[session] = Set(turns) }
            } catch { read.unread[session] = error }
        }
        standing[key] = read
        return read
    }

    static func pruneStateIfNoCheckpoints(dataRoot: URL, sessionId: String, prune: () throws -> Bool) throws -> Bool {
        _ = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: "checkpoint")
        return try standing.withLock { standing in
            let read = try Self.read(dataRoot, &standing)
            guard read.turns[sessionId]?.isEmpty != false, read.unread[sessionId] == nil else { return false }
            return try prune()
        }
    }

    public func remove(dataRoot: URL) throws {
        if let gap = ExperienceStore.at(dataRoot).owedGap { throw PersistenceCoreError.ioFailure(gap) }
        guard pendingMessageRuns == nil else {
            throw PersistenceCoreError.ioFailure("This turn still holds messages whose delivery has not been saved in the conversation.")
        }
        if sessionId == Attention.stream || attentionDeliveries?.isEmpty == false,
           let current = try Self.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId) {
            guard current.runId == runId, try !Attention.requiresSettlement(current, dataRoot: dataRoot) else {
                throw PersistenceCoreError.ioFailure("The checkpoint still holds unsettled attention or changed run identity.")
            }
        }
        let path = try Self.path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        try Self.standing.withLock { standing in
            do { try FileManager.default.removeItem(at: path) }
            catch let error as CocoaError where error.isFileAbsent {}
            standing[Self.key(dataRoot)]?.turns[sessionId]?.remove(turnId)
        }
    }

    static func setAside(dataRoot: URL, sessionId: String, turnId: String) throws {
        let path = try path(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
        try standing.withLock { standing in
            try FileManager.default.moveItem(at: path, to: path.appendingPathExtension("unreadable"))
            standing[key(dataRoot)]?.turns[sessionId]?.remove(turnId)
        }
    }

}
