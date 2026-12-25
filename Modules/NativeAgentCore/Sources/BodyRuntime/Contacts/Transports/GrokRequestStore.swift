import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `GrokRequestStore.swift` | Durable Grok request admission, reply retention, recovery and pruning; a receipt is kept while the conversation that asked still lacks its answer |

public struct GrokPendingRequest: Codable, Sendable, Equatable {
    public var lifeID: String?
    public let messageID: String
    public let peerID: String
    public let conversationID: String
    public var state: String
    public var runID: String?
    public var quiet: Bool?
    public var reply: String?
    public var seen: Bool?
    public var handOver: String?
    public var handOverError: String?
    public var settledAt: Date?
    public var route: AgentBridgeCompletionRoute?
}

public struct GrokRequestStore: Sendable {
    public let root: URL
    public init(dataRoot: URL) { root = dataRoot.appendingPathComponent("agents/grok-requests") }
    package func answeredRequests() throws -> [(message: String?, run: String?, chat: String?, modified: Date)] {
        let inventory: [URL]
        do { inventory = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        let files = try inventory
            .filter { $0.pathExtension == "json" }
            .map { file -> (URL, Date) in
                guard let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                    throw AgentConversationStore.Failure(message: "Grok request modification time is unavailable at \(file.path).")
                }
                return (file, modified)
            }
            .sorted { $0.1 > $1.1 }.prefix(20)
        return try files.compactMap { file, modified in
            let row = try load(file)
            guard row.state == "answered" else { return nil }
            return (row.messageID, row.runID, row.conversationID, modified)
        }
    }
    private func url(_ id: String) throws -> URL {
        guard UUID(uuidString: id)?.uuidString.lowercased() == id else { throw GrokLinkCredential.Failure.invalid }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root.appendingPathComponent(id + ".json")
    }
    public func create(id: String, peer: String, askedIn: String, route: AgentBridgeCompletionRoute, quiet: Bool = false,
                       now: Date = Date()) async throws -> GrokPendingRequest {
        guard NativeAgentChatSessionID.normalizedPathComponent(askedIn) == askedIn else { throw GrokLinkCredential.Failure.invalid }
        let file = try url(id)
        try await pruneSettled(now: now)
        return try CredentialFileLock.withLock(file) {
            guard !FileManager.default.fileExists(atPath: file.path) else { throw GrokLinkCredential.Failure.invalid }
            let request = GrokPendingRequest(lifeID: try DataRootLife.current(in: root.deletingLastPathComponent().deletingLastPathComponent()),
                messageID: id, peerID: peer, conversationID: askedIn,
                state: "sending", quiet: quiet ? true : nil, route: route)
            try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(request), to: file)
            return request
        }
    }
    public func kept(_ id: String, peer: String) throws -> GrokPendingRequest? {
        do { return try read(id, peer: peer) }
        catch CocoaError.fileReadNoSuchFile where SnapshotTailOpLog.fileStamp(root.appendingPathComponent(id + ".json")) == .absent { return nil }
    }
    public func read(_ id: String, peer: String) throws -> GrokPendingRequest {
        let value = try readReceipt(id)
        guard value.peerID == peer else { throw GrokLinkCredential.Failure.invalid }
        return value
    }

    package func readReceipt(_ id: String) throws -> GrokPendingRequest {
        guard UUID(uuidString: id)?.uuidString.lowercased() == id else { throw GrokLinkCredential.Failure.invalid }
        let value = try load(root.appendingPathComponent(id + ".json"))
        guard value.messageID == id else { throw GrokLinkCredential.Failure.invalid }
        return value
    }
    private func load(_ file: URL) throws -> GrokPendingRequest {
        let data = try Data(contentsOf: file)
        guard data.count <= 96 * 1024 else { throw GrokLinkCredential.Failure.invalid }
        var value = try JSONDecoder().decode(GrokPendingRequest.self, from: data)
        if try !DataRootLife.isCurrent(value.lifeID, in: root.deletingLastPathComponent().deletingLastPathComponent()),
           !Self.isSettled(value) {
            value.state = "stopped"
            value.handOver = DataRootLife.stoppedReason
        }
        return value
    }
    @discardableResult public func update(_ id: String, peer: String, _ edit: (inout GrokPendingRequest) throws -> Void) throws -> GrokPendingRequest {
        guard let result = try change(id, peer: peer, scope: nil, edit) else { throw CocoaError(.fileReadNoSuchFile) }
        return result
    }

    private func change(_ id: String, peer: String, scope: String?,
                        _ edit: (inout GrokPendingRequest) throws -> Void) throws -> GrokPendingRequest? {
        let file = try url(id)
        return try CredentialFileLock.withLock(file) {
            guard var value = try kept(id, peer: peer), scope == nil || value.conversationID == scope else { return nil }
            let before = value
            try edit(&value)
            value.settledAt = Self.isSettled(value) ? (value.settledAt ?? Date()) : nil
            guard value != before else { return value }
            try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(value), to: file)
            return value
        }
    }
    public func claimReply(_ reply: GrokReplyInput, peer: String) throws -> GrokPendingRequest {
        try update(reply.message_id, peer: peer) { value in
            if value.state == "answered", value.reply == reply.text { return }
            guard ["sending", "accepted", "outcome_unknown"].contains(value.state) else {
                throw GrokLinkCredential.Failure.invalid
            }
            value.state = "answered"
            value.reply = reply.text
            value.runID = nil
            if value.quiet != true { value.handOver = "pending" }
        }
    }

    public func shown(_ id: String, peer: String, by door: String, scope: String? = nil, matches: (String) -> Bool) throws {
        _ = try change(id, peer: peer, scope: scope) {
            guard $0.state == "answered", let saved = $0.reply, matches(saved) else { return }
            $0.seen = true
            if $0.handOver == "pending" { $0.handOver = "taken by " + door }
        }
    }

    private static func isSettled(_ value: GrokPendingRequest) -> Bool {
        (value.state == "answered" || value.state == "stopped" || value.state.hasPrefix("webhook refused the request (HTTP "))
            && !["pending", "running", "handing over"].contains(value.handOver ?? "")
    }

    private func waitingForReply() throws -> Set<String> {
        let dataRoot = root.deletingLastPathComponent().deletingLastPathComponent()
        return Set(try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: false).flatMap { $0.exchanges ?? [] }
            .filter { !$0.replied }.map { GrokBotRoute.messageID(for: $0) })
    }

    public func pruneSettled(now: Date = Date(), keeping: Set<URL> = []) async throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let files = try FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
        var settled: [(file: URL, date: Date)] = []
        for file in files where file.pathExtension == "json" {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id)?.uuidString.lowercased() == id,
                  let attributes = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  attributes.isRegularFile == true,
                  let value = try? load(file), value.messageID == id, Self.isSettled(value),
                  let date = value.settledAt ?? attributes.contentModificationDate else { continue }
            settled.append((file, date))
        }
        settled.sort { $0.date > $1.date }
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        let expired = settled.enumerated().filter { $0.offset >= 256 || $0.element.date < cutoff }
            .map(\.element).filter { !keeping.contains($0.file) }
        if expired.isEmpty { return }
        let unanswered: Set<String>
        do { unanswered = try waitingForReply() }
        catch {
            nativeLog("Grok receipts were kept because the conversations they answer did not read: %@", error.localizedDescription)
            return
        }
        for item in expired {
            try CredentialFileLock.withLock(item.file) {
                guard FileManager.default.fileExists(atPath: item.file.path) else { return }
                let current = try load(item.file)
                guard current.messageID == item.file.deletingPathExtension().lastPathComponent,
                      Self.isSettled(current), current.reply == nil || !unanswered.contains(current.messageID) else { return }
                let modified = try item.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                guard (current.settledAt ?? modified) == item.date else { return }
                try FileManager.default.removeItem(at: item.file)
            }
        }
    }
}
