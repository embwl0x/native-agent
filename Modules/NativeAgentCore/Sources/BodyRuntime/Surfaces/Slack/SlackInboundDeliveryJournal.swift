import Synchronization
import CryptoKit
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import os
// Blueprint: | `SlackInboundDeliveryJournal.swift` | Durable admission and canonical replies; generation uncertainty never authorizes replay |

enum SlackInboundDeliveryPhase: String, Codable, Sendable {
    case claimed
    case generating
    case prepared
    case dispatching
    case delivered
    case completedWithoutPost = "completed_without_post"
    case interrupted
    case outcomeUnknown = "outcome_unknown"
    case sentUnconfirmed = "sent_unconfirmed"
    case failedBeforeAnswer = "failed_before_answer"
    case stopped

    var isTerminal: Bool {
        [.delivered, .completedWithoutPost, .interrupted, .sentUnconfirmed, .failedBeforeAnswer, .stopped].contains(self)
    }
}

struct SlackPreparedUpload: Codable, Equatable, Sendable {
    let path: String
    let name: String
    let mime: String
    var wordsBefore: Int? = nil
    var ending: CarriedFile? = nil
}

struct SlackPreparedReply: Codable, Equatable, Sendable {
    enum Part: Sendable {
        case words(String)
        case file(Int)

        var text: String? {
            if case .words(let words) = self { return words }
            return nil
        }
    }

    let text: String
    var uploads: [SlackPreparedUpload]
    let fingerprint: String
    var notes: [String]? = nil
    var noticeFiles: [Int]? = nil
    var failedBeforeAnswer: Bool? = nil

    var confirmedPhase: SlackInboundDeliveryPhase { failedBeforeAnswer == true ? .failedBeforeAnswer : .delivered }

    static func make(text raw: String, uploads: [SlackPreparedUpload], failedBeforeAnswer: Bool = false) -> SlackPreparedReply {
        let text = TurnSecretRedactor.redactText(raw)
        let uploadIdentity = uploads
            .map { "\($0.path)\u{1F}\($0.name)\u{1F}\($0.mime)" }
            .joined(separator: "\u{1E}")
        let digest = SHA256.hash(data: Data("\(text)\u{1D}\(uploadIdentity)".utf8))
        return SlackPreparedReply(
            text: text,
            uploads: uploads,
            fingerprint: SHA256Hex.encode(digest), failedBeforeAnswer: failedBeforeAnswer
        )
    }

    private var passages: [Part] {
        TranscriptPlace.passages(text, places: uploads.map(\.wordsBefore)).flatMap { passage -> [Part] in
            switch passage {
            case .words(let words): SlackWebAPI.messageParts(words).map(Part.words)
            case .thing(let index): [.file(index)]
            }
        }
    }

    private func notice(_ index: Int) -> String? {
        guard uploads.indices.contains(index), let note = uploads[index].ending?.note(uploads[index].name, door: "Slack") else { return nil }
        return TurnSecretRedactor.redactText(note)
    }

    var notices: [String] { (notes ?? []) + (noticeFiles ?? []).compactMap(notice) }
    var parts: [Part] { passages + notices.map(Part.words) }
    var textParts: [String] { parts.compactMap(\.text) }
    var hasUnconfirmedFile: Bool { uploads.contains { $0.ending?.isUnconfirmed == true } }

    mutating func sendAgain(said: Int) {
        guard hasUnconfirmedFile else { return }
        let spoken = max(0, said - passages.count { $0.text != nil })
        let order = passages.compactMap { part -> Int? in
            if case .file(let index) = part, notice(index) != nil { return index }
            return nil
        }
        let indexed = noticeFiles ?? []
        let pending = (order.filter { !indexed.contains($0) } + indexed).suffix(max(0, notices.count - spoken))
        notes = Array(notices.prefix(spoken))
        noticeFiles = pending.filter { uploads.indices.contains($0) && uploads[$0].ending?.isUnconfirmed != true }
        for index in uploads.indices where uploads[index].ending?.isUnconfirmed == true { uploads[index].ending = nil }
    }

    func ended(_ index: Int, _ ending: CarriedFile) -> SlackPreparedReply {
        var reply = self
        reply.uploads[index].ending = ending
        if reply.notice(index) != nil { reply.noticeFiles = (noticeFiles ?? []) + [index] }
        return reply
    }

    func partFingerprint(_ index: Int, count: Int) -> String {
        if count == 1 { return fingerprint }
        return SHA256Hex.of(utf8: "\(fingerprint):\(index)")
    }
}

struct SlackInboundDeliveryRecord: Codable, Equatable, Sendable {
    var lifeID: String? = nil
    struct Rejection: Codable, Equatable, Sendable {
        let reason: String
        let preparedFingerprint: String
        let at: Date
    }

    let inbound: SlackInboundMessage
    var phase: SlackInboundDeliveryPhase
    var prepared: SlackPreparedReply?
    var dispatchStartedAt: Date?
    var updatedAt: Date
    var outcomeDetail: String?
    var assistantRunId: String? = nil
    var assistantSessionId: String? = nil
    var assistantOriginRunId: String? = nil
    var settledAssistantRuns: [String: String]? = nil
    var failedBeforeAnswer: Bool? = nil
    var lastRejection: Rejection? = nil
    var confirmedText: Bool? = nil
    var confirmedTextPartCount: Int? = nil
    var confirmedUploadCount: Int? = nil
    var previewMessageTs: String? = nil
    var previewCreationUnknown: Bool? = nil
    var completedWithoutPostTurnID: String? = nil
    var resolvedRetryInbound: SlackInboundMessage? = nil
    var claimedByRetryEventId: String? = nil

    var confirmedTextCount: Int { confirmedText == true ? (prepared?.textParts.count ?? 0) : (confirmedTextPartCount ?? 0) }

    var nextWordFingerprint: String? {
        guard let prepared, confirmedText != true else { return nil }
        let parts = prepared.parts
        let next = confirmedTextPartCount ?? 0
        var words = 0
        for part in parts {
            switch part {
            case .words:
                if words == next { return prepared.partFingerprint(next, count: parts.count { $0.text != nil }) }
                words += 1
            case .file(let index):
                if prepared.uploads[index].ending == nil { return nil }
            }
        }
        return nil
    }

    mutating func readUploads() {
        if let failedBeforeAnswer, prepared != nil, prepared?.failedBeforeAnswer == nil {
            prepared?.failedBeforeAnswer = failedBeforeAnswer
            self.failedBeforeAnswer = nil
        }
        for index in 0..<(confirmedUploadCount ?? 0) { prepared?.uploads[index].ending = .went }
        confirmedUploadCount = nil
    }

    var hasValidUploadProgress: Bool {
        guard (0...(prepared?.uploads.count ?? 0)).contains(confirmedUploadCount ?? 0) else { return false }
        guard let count = confirmedTextPartCount else { return true }
        return confirmedText != true && (0...(prepared?.textParts.count ?? 0)).contains(count)
    }

    var awaitsResend: Bool {
        phase == .prepared && lastRejection != nil && lastRejection?.preparedFingerprint == prepared?.fingerprint
    }

    var takesInput: Bool { !inbound.isAnswer && resolvedRetryInbound?.isAnswer != true }
    var holdsAdmission: Bool { !phase.isTerminal && !awaitsResend && (phase != .claimed || takesInput) }

    mutating func prepare(_ reply: SlackPreparedReply, priorVerdict: String?, now: Date) throws {
        switch priorVerdict {
        case nil: phase = .prepared
        case "completed": phase = reply.confirmedPhase
        case "sent_unconfirmed": phase = .sentUnconfirmed
        default: throw SlackInboundJournalError.malformed
        }
        prepared = reply
        dispatchStartedAt = nil
        updatedAt = now
        outcomeDetail = nil
    }
}

enum SlackInboundClaimOutcome: Sendable, Equatable {
    case claimed(SlackInboundDeliveryRecord)
    case alreadyDelivered
}

enum SlackInboundJournalError: Error, CustomStringConvertible {
    case malformed
    case saturated(Int)
    case missingClaim(String)

    var description: String {
        switch self {
        case .malformed:
            return "Slack inbound journal is malformed"
        case .saturated(let cap):
            return "Slack inbound journal has reached its pending limit (\(cap))"
        case .missingClaim(let eventId):
            return "Slack inbound journal has no claim for \(eventId)"
        }
    }
}

public actor SlackInboundDeliveryJournal {
    public struct RecoverySummary: Sendable, Equatable {
        public let pendingCount: Int
        public let unknownCount: Int
        let pendingLimit: Int
        public var isAtCapacity: Bool { pendingCount >= pendingLimit }
    }

    private struct File: Codable {
        var version = 1
        var records: [SlackInboundDeliveryRecord] = []
        var pendingLimit: Int?
        var botEventClaims: [String] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            records = try c.decode([SlackInboundDeliveryRecord].self, forKey: .records)
            pendingLimit = try c.decodeIfPresent(Int.self, forKey: .pendingLimit)
            botEventClaims = try c.decode([String].self, forKey: .botEventClaims)
        }
    }

    private let path: URL
    private let dataRoot: URL
    private let terminalCap = 500
    private let pendingCap = 100
    private let encoder: JSONEncoder
    private struct Handlers: Sendable {
        var active: Set<String> = []
    }
    private static let handlers = Mutex(Handlers())

    init(dataRoot: URL) {
        path = Self.path(dataRoot: dataRoot)
        self.dataRoot = dataRoot
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
    }

    nonisolated static func path(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("slack", isDirectory: true)
            .appendingPathComponent("inbound_delivery_journal.json")
    }

    public nonisolated static func recoverySummary(dataRoot: URL) throws -> RecoverySummary? {
        let path = path(dataRoot: dataRoot)
        guard let file = try loadFile(path: path) else { return nil }
        return RecoverySummary(
            pendingCount: file.records.count(where: \.holdsAdmission),
            unknownCount: file.records.count { $0.phase == .outcomeUnknown },
            pendingLimit: max(1, file.pendingLimit ?? 100)
        )
    }

    public nonisolated static func failedReplyClaims(dataRoot: URL) throws -> [(path: URL, at: String)] {
        let path = path(dataRoot: dataRoot)
        guard let file = try loadFile(path: path) else { return [] }
        return file.records.filter {
            $0.phase == .failedBeforeAnswer || $0.phase == .sentUnconfirmed && $0.prepared?.failedBeforeAnswer == true
        }.map {
            (path: path, at: NativeTimestampFormat.plainZulu($0.updatedAt))
        }
    }

    func claim(_ inbound: SlackInboundMessage, now: Date = Date()) throws -> SlackInboundClaimOutcome {
        try CredentialFileLock.withLock(path) {
            var file = try load()
            if let existing = file.records.first(where: { $0.inbound.eventId == inbound.eventId }) {
                return existing.phase.isTerminal ? .alreadyDelivered : .claimed(existing)
            }
            guard file.records.count(where: \.holdsAdmission) < pendingCap || inbound.text == "/retry resend" else {
                throw SlackInboundJournalError.saturated(pendingCap)
            }
            let record = SlackInboundDeliveryRecord(
                lifeID: try DataRootLife.current(in: dataRoot),
                inbound: inbound,
                phase: .claimed,
                prepared: nil,
                dispatchStartedAt: nil,
                updatedAt: now,
                outcomeDetail: nil
            )
            file.records.append(record)
            try save(file)
            return .claimed(record)
        }
    }

    func acquireHandler(eventId: String) -> Bool {
        Self.handlers.withLock { $0.active.insert(path.path + "\u{0}" + eventId).inserted }
    }

    func startHandler(eventId: String, operation: @escaping @Sendable () async -> Void) {
        let key = path.path + "\u{0}" + eventId
        Self.handlers.withLock { handlers in
            guard handlers.active.insert(key).inserted else { return }
            Task(priority: .userInitiated) {
                await operation()
                self.releaseHandler(eventId: eventId)
            }
        }
    }

    func reserveReply(_ inbound: SlackInboundMessage, reply: SlackPreparedReply?, runId: String,
                      sessionId: String, priorVerdict: String?) throws -> SlackInboundDeliveryRecord {
        try CredentialFileLock.withLock(path) {
            var file = try load()
            if let index = file.records.firstIndex(where: { $0.inbound.eventId == inbound.eventId }) {
                let record = file.records[index]
                guard record.inbound == inbound else { throw SlackInboundJournalError.malformed }
                if record.phase != .claimed {
                    guard record.assistantRunId == runId, record.assistantSessionId == sessionId,
                          reply == nil || record.prepared == nil || record.prepared?.fingerprint == reply?.fingerprint
                    else { throw SlackInboundJournalError.malformed }
                    return record
                }
                file.records.remove(at: index)
            }
            guard priorVerdict != nil || file.records.count(where: \.holdsAdmission) < pendingCap else {
                throw SlackInboundJournalError.saturated(pendingCap)
            }
            var record = SlackInboundDeliveryRecord(lifeID: try DataRootLife.current(in: dataRoot), inbound: inbound,
                phase: .generating, prepared: nil, dispatchStartedAt: nil, updatedAt: Date(), outcomeDetail: nil,
                assistantRunId: runId, assistantSessionId: sessionId, assistantOriginRunId: runId)
            if let reply { try record.prepare(reply, priorVerdict: priorVerdict, now: Date()) }
            file.records.append(record)
            try save(file)
            return record
        }
    }

    func claimBotEvent(eventId: String) throws -> Bool {
        try CredentialFileLock.withLock(path) {
            var file = try load()
            guard !file.botEventClaims.contains(eventId) else { return false }
            file.botEventClaims.append(eventId)
            if file.botEventClaims.count > Self.botEventClaimCap {
                let unresolved = Set(file.records.filter { !$0.phase.isTerminal }
                    .map { $0.inbound.eventId })
                var drops = file.botEventClaims.count - Self.botEventClaimCap
                file.botEventClaims = file.botEventClaims.filter { id in
                    guard drops > 0, id != eventId, !unresolved.contains(id) else { return true }
                    drops -= 1
                    return false
                }
            }
            try save(file)
            return true
        }
    }

    private static let botEventClaimCap = 1_000

    func releaseHandler(eventId: String) {
        Self.handlers.withLock { handlers in
            let key = path.path + "\u{0}" + eventId
            handlers.active.remove(key)
        }
    }

    func prepare(eventId: String, reply: SlackPreparedReply, priorVerdict: String? = nil) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            let saved = record.prepared ?? reply
            try record.prepare(saved, priorVerdict: priorVerdict, now: Date())
        }
    }

    func beginGeneration(eventId: String, runId: String, sessionId: String, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            record.phase = .generating
            record.updatedAt = now
            record.outcomeDetail = nil
            record.assistantRunId = runId
            record.assistantSessionId = sessionId
            record.assistantOriginRunId = runId
        }
    }

    func beginDispatch(eventId: String, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            record.phase = .dispatching
            record.dispatchStartedAt = now
            record.updatedAt = now
            record.outcomeDetail = nil
        }
    }

    func recordPreview(eventId: String, messageTs: String?, creationUnknown: Bool) throws {
        _ = try mutate(eventId: eventId) {
            $0.previewMessageTs = messageTs
            $0.previewCreationUnknown = creationUnknown
            $0.updatedAt = Date()
        }
    }

    func retryPrepared(eventId: String, detail: String, rejectionReason: String? = nil, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            if record.phase == .prepared, record.outcomeDetail == detail,
               rejectionReason == nil || record.lastRejection?.preparedFingerprint == record.prepared?.fingerprint { return }
            record.phase = .prepared
            record.dispatchStartedAt = nil
            record.updatedAt = now
            record.outcomeDetail = detail
            if let rejectionReason, let prepared = record.prepared {
                record.lastRejection = .init(reason: rejectionReason, preparedFingerprint: prepared.fingerprint, at: now)
            }
        }
    }

    func markSteered(eventId: String, turnID: String, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            record.phase = .completedWithoutPost
            record.completedWithoutPostTurnID = turnID
            record.updatedAt = now
            record.outcomeDetail = "Read by the agent's turn \(turnID); that turn's reply answers it."
        }
    }

    func markDelivered(eventId: String, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            guard let reply = record.prepared else { throw SlackInboundJournalError.malformed }
            record.phase = reply.confirmedPhase
            record.updatedAt = now
            record.outcomeDetail = nil
        }
    }

    func markSilent(eventId: String, turnID: String, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            record.phase = .completedWithoutPost
            record.completedWithoutPostTurnID = turnID
            record.updatedAt = now
            record.outcomeDetail = "The agent's turn \(turnID) ended silently."
        }
    }

    func confirmWords(eventId: String) throws {
        _ = try mutate(eventId: eventId) {
            let next = $0.confirmedTextCount + 1, count = $0.prepared?.textParts.count ?? 0
            guard next <= count else { throw SlackInboundJournalError.malformed }
            $0.confirmedText = next == count
            $0.confirmedTextPartCount = next == count ? nil : next
            $0.phase = .prepared
            $0.dispatchStartedAt = nil
            $0.updatedAt = Date()
        }
    }

    func keepReply(eventId: String, _ reply: SlackPreparedReply) throws {
        _ = try mutate(eventId: eventId) {
            guard $0.prepared?.fingerprint == reply.fingerprint else { throw SlackInboundJournalError.malformed }
            let said = $0.confirmedTextCount
            $0.prepared = reply
            $0.confirmedText = nil
            $0.confirmedTextPartCount = said
            $0.updatedAt = Date()
        }
    }

    func markOutcomeUnknown(eventId: String, detail: String, now: Date = Date()) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) { record in
            record.phase = .outcomeUnknown
            record.updatedAt = now
            record.outcomeDetail = detail
        }
    }

    func interruptGeneration(eventId: String, detail: String) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) {
            guard ($0.phase == .generating || $0.phase == .outcomeUnknown), $0.prepared == nil else {
                throw SlackInboundJournalError.malformed
            }
            $0.phase = .interrupted
            $0.updatedAt = Date()
            $0.outcomeDetail = detail
        }
    }

    func retryInterruptedGeneration(for inbound: SlackInboundMessage) throws -> SlackInboundDeliveryRecord? {
        try CredentialFileLock.withLock(path) {
            var file = try load()
            let retries = file.records.filter { $0.resolvedRetryInbound != nil }
            let previouslyRetried = Set(retries.compactMap { $0.resolvedRetryInbound?.eventId })
            let supersededSources = Set(retries.compactMap { record in
                record.phase == .interrupted ? nil : record.resolvedRetryInbound?.eventId
            })
            guard let command = file.records.firstIndex(where: {
                $0.inbound.eventId == inbound.eventId && $0.phase == .claimed && $0.resolvedRetryInbound == nil
            }),
                  let index = file.records.indices.filter({ index in
                      let record = file.records[index]
                      return record.takesInput && record.phase == .interrupted && record.prepared == nil
                          && record.claimedByRetryEventId == nil && !previouslyRetried.contains(record.inbound.eventId)
                          && !supersededSources.contains(record.resolvedRetryInbound?.eventId ?? record.inbound.eventId)
                          && record.inbound.sessionKey == inbound.sessionKey && record.inbound.userId == inbound.userId
                  }).max(by: { file.records[$0].updatedAt < file.records[$1].updatedAt }) else { return nil }
            let interrupted = file.records[index]
            guard let session = interrupted.assistantSessionId else { throw SlackInboundJournalError.malformed }
            let source = interrupted.resolvedRetryInbound ?? interrupted.inbound
            file.records[command].resolvedRetryInbound = source
            file.records[command].assistantSessionId = session
            file.records[command].updatedAt = Date()
            for i in file.records.indices where file.records[i].phase == .interrupted
                && file.records[i].claimedByRetryEventId == nil
                && (file.records[i].resolvedRetryInbound?.eventId ?? file.records[i].inbound.eventId) == source.eventId {
                file.records[i].claimedByRetryEventId = inbound.eventId
            }
            let record = file.records[command]
            try save(file)
            return record
        }
    }

    func settleUnconfirmed(eventId: String) throws -> SlackInboundDeliveryRecord {
        try mutate(eventId: eventId) {
            $0.phase = .sentUnconfirmed
            $0.updatedAt = Date()
        }
    }

    func unresolved() throws -> [SlackInboundDeliveryRecord] {
        try load().records
            .filter(\.holdsAdmission)
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    func record(eventId: String) throws -> SlackInboundDeliveryRecord? {
        try load().records.first { $0.inbound.eventId == eventId }
    }

    func answerRecord(runId: String, originRunId: String) throws -> SlackInboundDeliveryRecord? {
        try load().records.first { $0.assistantRunId == runId
            || $0.assistantRunId == originRunId
            || $0.assistantOriginRunId == originRunId
            || $0.settledAssistantRuns?[runId] != nil }
    }

    func retrySavedReply(for inbound: SlackInboundMessage) throws -> SlackInboundDeliveryRecord? {
        try CredentialFileLock.withLock(path) {
            var file = try load()
            guard let command = file.records.firstIndex(where: { $0.inbound.eventId == inbound.eventId && $0.phase == .claimed }) else { return nil }
            let matching = file.records.indices.filter { index in
                let source = file.records[index].inbound
                return source.sessionKey == inbound.sessionKey && source.userId == inbound.userId
            }
            func older(_ first: Int, _ second: Int) -> Bool { file.records[first].updatedAt < file.records[second].updatedAt }
            let rejected = matching.filter { file.records[$0].awaitsResend }.max(by: older)
            let now = Date()
            let original: Int
            if let rejected {
                original = rejected
                file.records[original].lastRejection = nil
                file.records[command].prepared = file.records[original].prepared
                file.records[command].phase = .delivered
            } else {
                guard let saved = matching.filter({ file.records[$0].phase == .sentUnconfirmed }).max(by: older),
                      file.records[saved].prepared != nil, file.records[saved].assistantSessionId != nil else { return nil }
                original = saved
                file.records[original].phase = .prepared
                file.records[original].dispatchStartedAt = nil
                file.records[original].previewCreationUnknown = nil
                file.records[command].phase = .delivered
                file.records[command].outcomeDetail = nil
            }
            let said = file.records[original].confirmedTextCount
            file.records[original].prepared?.sendAgain(said: said)
            file.records[original].outcomeDetail = nil
            file.records[original].updatedAt = now
            file.records[command].updatedAt = now
            let record = file.records[original]
            try save(file)
            return record
        }
    }

    func prepareSuccessor(eventId: String, response: SlackPreparedReply, runId: String, sessionId: String, priorVerdict: String?) throws {
        _ = try mutate(eventId: eventId) {
            if let priorRun = $0.assistantRunId { $0.settledAssistantRuns = ($0.settledAssistantRuns ?? [:])
                .merging([priorRun: $0.phase.rawValue], uniquingKeysWith: { first, _ in first }) }
            $0.assistantOriginRunId = $0.assistantOriginRunId ?? $0.assistantRunId
            $0.assistantRunId = runId; $0.assistantSessionId = sessionId
            try $0.prepare(response, priorVerdict: priorVerdict, now: Date())
            $0.lastRejection = nil
            $0.confirmedText = nil; $0.confirmedUploadCount = nil
            $0.confirmedTextPartCount = nil; $0.completedWithoutPostTurnID = nil
            $0.previewMessageTs = nil; $0.previewCreationUnknown = nil
        }
    }

    private func mutate(
        eventId: String,
        update: (inout SlackInboundDeliveryRecord) throws -> Void
    ) throws -> SlackInboundDeliveryRecord {
        try CredentialFileLock.withLock(path) {
            var file = try load()
            guard let index = file.records.firstIndex(where: { $0.inbound.eventId == eventId }) else {
                throw SlackInboundJournalError.missingClaim(eventId)
            }
            let previous = file.records[index]
            try update(&file.records[index])
            let result = file.records[index]
            if result != previous { try save(file) }
            return result
        }
    }

    private func load() throws -> File {
        try Self.loadFile(path: path) ?? File()
    }

    nonisolated private static func loadFile(path: URL) throws -> File? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw SlackInboundJournalError.malformed
            }
        } catch CocoaError.fileReadNoSuchFile { return nil }
        let data = try Data(contentsOf: path)
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var file = try decoder.decode(File.self, from: data)
            guard file.version == 1,
                  Set(file.records.map { $0.inbound.eventId }).count == file.records.count,
                  file.records.allSatisfy({
                      !$0.inbound.eventId.isEmpty && $0.hasValidUploadProgress
                        && ($0.phase == .completedWithoutPost ? $0.completedWithoutPostTurnID?.isEmpty == false : true)
                        && ($0.phase == .claimed || $0.phase == .generating || $0.phase == .interrupted
                            || $0.phase == .delivered || $0.phase == .completedWithoutPost
                            || $0.phase == .outcomeUnknown || $0.phase == .failedBeforeAnswer || $0.phase == .stopped || $0.prepared != nil)
                  }) else { throw SlackInboundJournalError.malformed }
            for i in file.records.indices { file.records[i].readUploads() }
            let life = try DataRootLife.current(in: path.deletingLastPathComponent().deletingLastPathComponent())
            for i in file.records.indices where file.records[i].phase != .delivered && file.records[i].phase != .completedWithoutPost
                && DataRootLife.life(of: file.records[i].lifeID) != life {
                file.records[i].phase = .stopped
                file.records[i].outcomeDetail = DataRootLife.stoppedReason
            }
            return file
        } catch {
            throw SlackInboundJournalError.malformed
        }
    }

    private func save(_ source: File) throws {
        guard source.records.allSatisfy(\.hasValidUploadProgress) else { throw SlackInboundJournalError.malformed }
        var file = source
        if file.records.count > terminalCap {
            var terminal = file.records.filter { $0.phase.isTerminal }
            if terminal.count > terminalCap {
                let referenced = try ReplyCompletionLedger.unsettledAnswerRuns(dataRoot: dataRoot)
                terminal.sort { $0.updatedAt > $1.updatedAt }
                file.records.removeAll { $0.phase.isTerminal }
                var ordinary: [SlackInboundDeliveryRecord] = []
                for record in terminal {
                    if record.assistantRunId.map(referenced.contains) == true || record.assistantOriginRunId.map(referenced.contains) == true
                        || record.settledAssistantRuns?.keys.contains(where: referenced.contains) == true {
                        file.records.append(record)
                    } else if ordinary.count < terminalCap { ordinary.append(record) }
                }
                file.records += ordinary
            }
        }
        file.pendingLimit = pendingCap
        let directory = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard NativePrivateFile.write(try encoder.encode(file), to: path) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
