import Foundation
import Synchronization
import NativeAgentShared
import CryptoKit
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramUpdateInbox.swift` | Checked Telegram update admission, mutation and indexed claim storage; a claim is found through its index by conversation, run and chat, and an unreadable one is set aside alone. An index that owed nothing owes nothing until it changes. |

enum TelegramUpdateInboxError: Error, LocalizedError, Equatable {
    case malformedClaim(String)
    case mismatchedUpdateId(expected: Int, actual: Int)
    case unavailableClaim(String, String)

    var errorDescription: String? {
        switch self {
        case .malformedClaim(let name):
            return """
                telegram_claim_malformed: Inbox claim \(name) is malformed. Its delivery outcome is unknown.
                """
        case .mismatchedUpdateId(let expected, let actual):
            return """
                telegram_claim_mismatch: Inbox claim ID is \(actual), expected \(expected). Its delivery outcome is unknown.
                """
        case .unavailableClaim(let name, let reason):
            return """
                telegram_claim_unavailable: Inbox claim \(name) cannot be read right now: \(reason) Its delivery outcome is unknown until it reads.
                """
        }
    }
}

public struct TelegramUpdateInbox: Sendable {
    let directory: URL
    let dataRoot: URL

    init(offsetURL: URL, dataRoot: URL) {
        self.dataRoot = dataRoot
        let parent = offsetURL.deletingLastPathComponent()
        if parent.lastPathComponent == "telegram" {
            self.directory = parent.appendingPathComponent("update_inbox", isDirectory: true)
        } else {
            self.directory = parent.appendingPathComponent(
                offsetURL.lastPathComponent + ".inbox",
                isDirectory: true
            )
        }
    }

    init(directory: URL, dataRoot: URL) { self.directory = directory; self.dataRoot = dataRoot }


    func repairFailure(_ error: Error, dataRoot: URL, effects: ToolFailureError.Effects = .none) -> ToolFailureError {
        let name: String
        switch error {
        case TelegramUpdateInboxError.malformedClaim(let claim): name = claim
        case TelegramUpdateInboxError.mismatchedUpdateId(let expected, _): name = "\(expected).json"
        case TelegramUpdateInboxError.unavailableClaim(let claim, _): name = claim
        default: name = indexPath.lastPathComponent
        }
        let owner = directory.appendingPathComponent(name).path
        let inbox = NativeAgentWorkspaceRoot.relativePath(directory.path, under: dataRoot.path) ?? directory.path
        let next = ToolFailureError.call("app", ["action": .string("telegram.repair"), "args": .object(["inbox": .string(inbox)])])
        return ToolFailureError("Telegram admission recovery failed at \(owner): \(error.localizedDescription) Call telegram.repair for \(inbox).",
            effects: effects, owner: owner, nextCall: next)
    }

    static func inboxes(dataRoot: URL) throws -> [TelegramUpdateInbox] {
        let telegram = dataRoot.appendingPathComponent("telegram", isDirectory: true)
        let bots = telegram.appendingPathComponent("bots", isDirectory: true)
        var directories = [telegram.appendingPathComponent("update_inbox", isDirectory: true)]
        if FileManager.default.fileExists(atPath: bots.path) {
            for bot in try FileManager.default.contentsOfDirectory(at: bots, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                where try bot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                directories += try FileManager.default.contentsOfDirectory(at: bot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                    .filter { $0.lastPathComponent.hasSuffix(".inbox") }
            }
        }
        return directories.filter { FileManager.default.fileExists(atPath: $0.path) }.map { Self(directory: $0, dataRoot: dataRoot) }
    }

    public static func failedReplyClaims(dataRoot: URL) async throws -> [(path: URL, at: String)] {
        var claims: [(path: URL, at: String)] = []
        for inbox in try inboxes(dataRoot: dataRoot) {
            claims += try await DurableFiles.withFileLock(inbox.indexPath) {
                try await inbox.loadIndex().entries.values.filter { $0.phase == .failedBeforeAnswer }
                    .map {
                        let path = inbox.claimPath(updateId: $0.updateId)
                        return (path: path, at: try inbox.decodeClaim(at: path).updatedAt)
                    }
            }
        }
        return claims
    }

    func claimFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    }

    static let incompleteLookup = "A Telegram claim that may belong to this reply cannot be read, so a new reply claim could resend an answer; "
        + "telegram.repair sets it right."

    func claims(conversation: String, runs: Set<String>? = nil, chat: Int? = nil) async throws
        -> (claims: [TelegramUpdateClaim], complete: Bool) {
        try await DurableFiles.withFileLock(indexPath) {
            var index = try await loadIndex()
            let loaded = index.entries
            var found: [TelegramUpdateClaim] = []
            var complete = true
            let candidates = loaded.values.filter { entry in
                if entry.damaged == true { return entry.couldMatch(conversation: conversation, runs: runs, chat: chat) }
                return entry.runs == nil || entry.matches(conversation: conversation, runs: runs, chat: chat)
            }
            for entry in candidates.sorted(by: { $0.updateId < $1.updateId }) {
                if entry.damaged == true {
                    if FileManager.default.fileExists(atPath: claimPath(updateId: entry.updateId).path) { complete = false }
                    continue
                }
                guard let claim = try readClaim(entry, settingAsideIn: &index) else { complete = false; continue }
                if InboxClaimIndex.Entry(claim).matches(conversation: conversation, runs: runs, chat: chat) { found.append(claim) }
            }
            if index.entries != loaded { try await writeIndex(index) }
            return (claims: found.sorted { $0.updatedAt < $1.updatedAt }, complete: complete)
        }
    }

    func readClaim(_ entry: InboxClaimIndex.Entry, settingAsideIn index: inout InboxClaimIndex) throws -> TelegramUpdateClaim? {
        do { return try decodeClaim(at: claimPath(updateId: entry.updateId)) }
        catch let error as TelegramUpdateInboxError {
            nativeLog("%@", error.localizedDescription)
            if case .unavailableClaim = error { return nil }
            index.entries[entry.updateId] = entry.setAside
            return nil
        }
    }

    static func replyUpdateID(runId: String) -> Int {
        -1 - SHA256.hash(data: Data(runId.utf8)).prefix(7).reduce(0) { ($0 << 8) | Int($1) }
    }

    func reserveReply(runId: String, sessionId: String, destination: TelegramDestination,
                      delivery: TelegramAssistantDeliveryState, priorVerdict: String?, fromUserId: Int?) async throws -> TelegramUpdateClaim {
        let updateId = Self.replyUpdateID(runId: runId)
        let path = claimPath(updateId: updateId)
        return try await withClaimMutationLock(path) { index in
            guard index.entries[updateId]?.damaged != true else {
                throw ToolFailureError("Telegram reply claim \(updateId).json was set aside by telegram.repair. Its delivery outcome is unknown.",
                    effects: .unknown, recovery: .terminal)
            }
            if FileManager.default.fileExists(atPath: path.path) {
                let claim = try decodeClaim(at: path)
                guard claim.assistantRunId == runId, claim.assistantSessionId == sessionId,
                      claim.update.message?.destination == destination,
                      claim.assistantDelivery?.reply == delivery.reply else { throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent) }
                try await upsertIndex(claim, in: index)
                return claim
            }
            guard index.entries[updateId] == nil else { throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent) }
            if let unavailable = index.entries.values.filter({ $0.damaged == true && $0.mayHold(conversation: sessionId, chat: destination.chatId) })
                .map(\.updateId).min() {
                throw ToolFailureError("Telegram claim \(unavailable).json is unavailable and its associated run is unknown. A new reply claim could resend an answer.",
                    effects: .unknown, recovery: .terminal)
            }
            var saved = delivery
            saved.outcomeUnknown = priorVerdict != nil
            let now = NativeTimestampFormat.fractionalZulu(Date())
            var claim = TelegramUpdateClaim(lifeID: try DataRootLife.current(in: dataRoot), updateId: updateId,
                update: TelegramUpdate(updateId: updateId, message: TelegramMessage(messageId: updateId,
                    chatId: destination.chatId, messageThreadId: destination.threadId,
                    fromUserId: fromUserId)),
                phase: priorVerdict == nil ? .processing : .sentUnconfirmed,
                assistantDelivery: saved, assistantRunId: runId, assistantSessionId: sessionId,
                resolvedRetryText: nil, resolvedRetryMessage: nil,
                resolvedSessionId: nil, claimedAt: now, updatedAt: now)
            if let priorVerdict { claim.settledAssistantRuns[runId] = priorVerdict }
            try await write(claim, to: path)
            try await upsertIndex(claim, in: index)
            return claim
        }
    }

    @discardableResult
    func ensurePending(_ update: TelegramUpdate) async throws -> TelegramUpdateClaim? {
        guard update.updateId >= 0, update.hasValidInboxID else {
            throw TelegramUpdateInboxError.malformedClaim("\(update.updateId).json")
        }
        let path = claimPath(updateId: update.updateId)
        return try await withClaimMutationLock(path) { index in
            guard index.entries[update.updateId]?.damaged != true else { return nil }
            if FileManager.default.fileExists(atPath: path.path) {
                let existing = try decodeClaim(at: path)
                try await upsertIndex(existing, in: index)
                return existing
            }
            guard index.entries[update.updateId] == nil else { throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent) }
            let now = NativeTimestampFormat.fractionalZulu(Date())
            let claim = TelegramUpdateClaim(
                lifeID: try DataRootLife.current(in: dataRoot),
                updateId: update.updateId,
                update: update,
                phase: .pending,
                resolvedRetryText: nil,
                resolvedRetryMessage: nil,
                resolvedSessionId: nil,
                claimedAt: now,
                updatedAt: now
            )
            try await write(claim, to: path)
            try await upsertIndex(claim, in: index)
            return claim
        }
    }

    @discardableResult
    func transition(
        updateId: Int,
        from allowed: Set<TelegramUpdateClaimPhase>,
        to phase: TelegramUpdateClaimPhase,
        assistantRunId: String? = nil,
        assistantSessionId: String? = nil,
        resolvedRetryText: String? = nil,
        resolvedRetryMessage: TelegramMessage? = nil,
        resolvedRetrySourceSessionId: String? = nil,
        resolvedSessionId: String? = nil,
        quarantineReason: String? = nil,
        noRecoverableAnswer: Bool? = nil
    ) async throws -> TelegramUpdateClaim {
        let path = claimPath(updateId: updateId)
        return try await withClaimMutationLock(path) { index in
            let current = try decodeClaim(at: path)
            guard allowed.contains(current.phase) else { return current }
            if let resolvedSessionId {
                guard NativeAgentChatSessionID.normalizedPathComponent(resolvedSessionId) != nil,
                      current.resolvedSessionId == nil || current.resolvedSessionId == resolvedSessionId else {
                    throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
                }
            }
            var next = current
            next.phase = phase
            next.assistantRunId = assistantRunId ?? current.assistantRunId
            next.assistantSessionId = assistantSessionId ?? current.assistantSessionId
            next.quarantineReason = quarantineReason ?? current.quarantineReason
            next.resolvedRetryText = resolvedRetryText ?? current.resolvedRetryText
            next.resolvedRetryMessage = resolvedRetryMessage ?? current.resolvedRetryMessage
            next.resolvedRetrySourceSessionId = resolvedRetrySourceSessionId ?? current.resolvedRetrySourceSessionId
            next.resolvedSessionId = resolvedSessionId ?? current.resolvedSessionId
            if let noRecoverableAnswer { next.noRecoverableAnswer = noRecoverableAnswer }
            if phase == .pending { next.begun = nil }
            guard next != current else { return current }
            next.updatedAt = NativeTimestampFormat.fractionalZulu(Date())
            try await write(next, to: path)
            try await upsertIndex(next, in: index)
            return next
        }
    }

    func claim(updateId: Int) throws -> TelegramUpdateClaim {
        try decodeClaim(at: claimPath(updateId: updateId))
    }

    @discardableResult
    func recordAssistantDelivery(
        updateId: Int,
        delivery: TelegramAssistantDeliveryState?,
        recovering: Bool = false,
        failedBeforeAnswer: Bool = false
    ) async throws -> TelegramAssistantDeliveryState? {
        let path = claimPath(updateId: updateId)
        return try await withClaimMutationLock(path) { index in
            var current = try decodeClaim(at: path)
            let previous = current
            if failedBeforeAnswer { current.failedBeforeAnswer = true }
            if recovering, var retained = current.assistantDelivery {
                if retained.isPreview, let delivery, !delivery.isPreview {
                    retained.reply = delivery.reply
                    retained.runs = delivery.runs
                    retained.imagePaths = delivery.imagePaths
                    retained.previewPending = false
                } else if retained.imagePaths == nil { retained.imagePaths = delivery?.imagePaths }
                current.assistantDelivery = retained
            } else {
                current.assistantDelivery = delivery
                current.noRecoverableAnswer = delivery == nil
            }
            if let saved = current.assistantDelivery,
               [.completed, .sentUnconfirmed, .failedBeforeAnswer].contains(current.phase),
               saved.rejectionReason == nil, !saved.settled {
                current.phase = .outcomeUnknown
            }
            if current != previous {
                current.updatedAt = NativeTimestampFormat.fractionalZulu(Date())
                if current.phase != previous.phase { try await upsertIndex(current, in: index) }
                try await write(current, to: path)
            }
            return current.assistantDelivery
        }
    }

    func withAssistantDeliveryLock<T: Sendable>(
        updateId: Int,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        try await DurableFiles.withFileLock(claimPath(updateId: updateId).appendingPathExtension("delivery"), body)
    }

    func prepareSuccessor(updateId: Int, runId: String, sessionId: String, delivery: TelegramAssistantDeliveryState) async throws {
        let path = claimPath(updateId: updateId)
        try await withClaimMutationLock(path) { index in
            var claim = try decodeClaim(at: path)
            guard claim.assistantRunId != runId else { return }
            guard claim.settledAssistantRuns[runId] == nil,
                  let priorRun = claim.assistantRunId, let prior = claim.assistantDelivery else {
                throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
            }
            switch prior.status {
            case .delivered: claim.settledAssistantRuns[priorRun] = claim.failedBeforeAnswer ? "failed_before_answer" : "completed"
            case .unconfirmed: claim.settledAssistantRuns[priorRun] = "sent_unconfirmed"
            case .pending, .preview, .uncertainPreview: throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
            }
            claim.assistantOriginRunId = claim.assistantOriginRunId ?? claim.assistantRunId
            claim.assistantRunId = runId
            claim.assistantSessionId = sessionId
            claim.assistantDelivery = delivery
            claim.noRecoverableAnswer = false
            claim.failedBeforeAnswer = false
            claim.phase = .outcomeUnknown
            claim.updatedAt = NativeTimestampFormat.fractionalZulu(Date())
            try await upsertIndex(claim, in: index)
            try await write(claim, to: path)
        }
    }

    private static let nothingOwed = Mutex<[URL: SnapshotTailOpLog.FileStamp]>([:])

    func recoverableClaims() async throws -> [TelegramUpdateClaim] {
        if let settled = Self.nothingOwed.withLock({ $0[indexPath] }), settled == SnapshotTailOpLog.fileStamp(indexPath) { return [] }
        return try await DurableFiles.withFileLock(indexPath) {
            try await recoverableClaimsLocked()
        }
    }

    private func recoverableClaimsLocked() async throws -> [TelegramUpdateClaim] {
        let stamp = SnapshotTailOpLog.fileStamp(indexPath)
        var index = try await loadIndex()
        let loaded = index.entries
        var recovered: [TelegramUpdateClaim] = [], unread = false
        let candidates = loaded.values.filter { $0.damaged != true && ($0.recoverable || $0.runs == nil) }
        for entry in candidates.sorted(by: { $0.updateId < $1.updateId }) {
            guard let claim = try readClaim(entry, settingAsideIn: &index) else { unread = true; continue }
            if entry.recoverable, claim.phase != .stopped { recovered.append(claim) }
            let current = InboxClaimIndex.Entry(claim)
            if current != entry { index.entries[entry.updateId] = current }
        }
        let changed = index.entries != loaded
        if changed { try await writeIndex(index) }
        let settled = recovered.isEmpty && !unread && !changed && stamp != .absent ? stamp : nil
        Self.nothingOwed.withLock { $0[indexPath] = settled }
        return recovered
    }

    func claimPath(updateId: Int) -> URL {
        directory.appendingPathComponent("\(updateId).json", isDirectory: false)
    }

    var indexPath: URL {
        directory.appendingPathComponent("claims_index.json", isDirectory: false)
    }

    private func withClaimMutationLock<T: Sendable>(
        _ path: URL,
        _ body: @Sendable (InboxClaimIndex) async throws -> T
    ) async throws -> T {
        try await DurableFiles.withFileLock(indexPath) {
            let index = try await loadIndex()
            return try await DurableFiles.withFileLock(path) { try await body(index) }
        }
    }

    func decodeClaim(at path: URL) throws -> TelegramUpdateClaim {
        let bytes: Data
        do {
            let values = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
            }
            bytes = try Data(contentsOf: path)
        } catch let error as CocoaError where error.isFileAbsent {
            throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
        } catch let error as TelegramUpdateInboxError {
            throw error
        } catch {
            throw TelegramUpdateInboxError.unavailableClaim(path.lastPathComponent, error.localizedDescription)
        }
        var claim: TelegramUpdateClaim
        do {
            claim = try JSONDecoder().decode(TelegramUpdateClaim.self, from: bytes)
        } catch {
            throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
        }
        guard path.lastPathComponent == "\(claim.updateId).json",
              claim.update.hasValidInboxID, !claim.claimedAt.isEmpty, !claim.updatedAt.isEmpty,
              claim.phase != .quarantined || claim.quarantineReason != nil,
              claim.settledAssistantRuns.allSatisfy({ !$0.key.isEmpty && ["completed", "sent_unconfirmed", "failed_before_answer"].contains($0.value) }) else {
            throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
        }
        guard claim.update.updateId == claim.updateId else {
            throw TelegramUpdateInboxError.mismatchedUpdateId(expected: claim.updateId, actual: claim.update.updateId)
        }
        if let delivery = claim.assistantDelivery {
            guard !delivery.reply.isEmpty || !(delivery.imagePaths ?? []).isEmpty || delivery.previewPending == true,
                  delivery.confirmedMessageIds.count <= delivery.packets().joined().count,
                  (0...(delivery.imagePaths?.count ?? 0)).contains(delivery.confirmedImageCount ?? 0) else {
                throw TelegramUpdateInboxError.malformedClaim(path.lastPathComponent)
            }
        }
        if try !DataRootLife.isCurrent(claim.lifeID, in: dataRoot)
            && (claim.phase != .completed || !claim.isSettled) {
            claim.phase = .stopped
            claim.quarantineReason = DataRootLife.stoppedReason
        }
        return claim
    }

    private func write(_ claim: TelegramUpdateClaim, to path: URL) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try await DurableFiles.writeDataAtomicDurableAsync(encoder.encode(claim), to: path)
    }

    func loadIndex() async throws -> InboxClaimIndex {
        guard FileManager.default.fileExists(atPath: indexPath.path) else {
            guard try !claimFiles().contains(where: { Self.claimID($0) != nil || Self.archivedClaimID($0) != nil }) else {
                throw TelegramUpdateInboxError.malformedClaim(indexPath.lastPathComponent)
            }
            let initial = InboxClaimIndex()
            try await writeIndex(initial)
            return initial
        }
        let data: Data
        do {
            data = try Data(contentsOf: indexPath)
        } catch {
            throw TelegramUpdateInboxError.malformedClaim(indexPath.lastPathComponent)
        }
        let index: InboxClaimIndex
        do { index = try JSONDecoder().decode(InboxClaimIndex.self, from: data) }
        catch { throw TelegramUpdateInboxError.malformedClaim(indexPath.lastPathComponent) }
        guard index.isValid else {
            throw TelegramUpdateInboxError.malformedClaim(indexPath.lastPathComponent)
        }
        return index
    }

    func writeIndex(_ index: InboxClaimIndex) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await DurableFiles.writeDataAtomicDurableAsync(
            JSONEncoder().encode(index),
            to: indexPath
        )
        StoreChangeBus.shared.emit(StoreChange(store: .replyDelivery, path: indexPath))
    }

    func rewrite(_ claim: TelegramUpdateClaim, in index: InboxClaimIndex) async throws {
        var claim = claim
        claim.updatedAt = NativeTimestampFormat.fractionalZulu(Date())
        try await write(claim, to: claimPath(updateId: claim.updateId))
        try await upsertIndex(claim, in: index)
    }

    private func upsertIndex(_ claim: TelegramUpdateClaim, in loaded: InboxClaimIndex) async throws {
        var index = loaded
        let entry = InboxClaimIndex.Entry(claim)
        guard index.entries[claim.updateId] != entry else { return }
        index.entries[claim.updateId] = entry
        try await writeIndex(index)
    }
}

struct InboxClaimIndex: Codable, Sendable {
    struct Entry: Codable, Sendable, Equatable {
        let updateId: Int
        let phase: TelegramUpdateClaimPhase
        var damaged: Bool? = nil
        var runs: [String]? = nil
        var conversation: String? = nil
        var chat: Int? = nil

        var recoverable: Bool { [.pending, .processing, .awaitingSpeechPermission, .outcomeUnknown].contains(phase) }

        func isValid(for id: Int) -> Bool {
            id == updateId && (damaged != true || phase == .quarantined)
        }

        func matches(conversation: String, runs wanted: Set<String>?, chat wantedChat: Int?) -> Bool {
            self.conversation == conversation && (wantedChat.map { $0 == chat } ?? true)
                && (wanted.map { !$0.isDisjoint(with: runs ?? []) } ?? true)
        }

        func couldMatch(conversation wanted: String, runs wantedRuns: Set<String>?, chat wantedChat: Int?) -> Bool {
            guard let runs else { return true }
            return (conversation.map { $0 == wanted } ?? true)
                && (wantedChat.map { asked in chat.map { $0 == asked } ?? true } ?? true)
                && (wantedRuns.map { !$0.isDisjoint(with: runs) } ?? true)
        }

        func mayHold(conversation wanted: String, chat wantedChat: Int) -> Bool {
            !((conversation.map { $0 != wanted } ?? false) && (chat.map { $0 != wantedChat } ?? false))
        }

        var setAside: Self {
            Self(updateId: updateId, phase: .quarantined, damaged: true, runs: runs, conversation: conversation, chat: chat)
        }
    }

    let schemaVersion: Int
    var entries: [Int: Entry]

    init(claims: [TelegramUpdateClaim] = []) {
        self.schemaVersion = 1
        self.entries = Dictionary(claims.map { ($0.updateId, Entry($0)) }, uniquingKeysWith: { first, _ in first })
    }

    var isValid: Bool {
        schemaVersion == 1
            && entries.allSatisfy { id, entry in entry.isValid(for: id) }
    }
}

extension InboxClaimIndex.Entry {
    init(_ claim: TelegramUpdateClaim) {
        self.init(updateId: claim.updateId, phase: claim.phase,
                  runs: Set(claim.settledAssistantRuns.keys).union([claim.assistantRunId, claim.assistantOriginRunId].compactMap { $0 }).sorted(),
                  conversation: claim.assistantSessionId ?? claim.resolvedSessionId, chat: claim.update.message?.chatId)
    }
}
