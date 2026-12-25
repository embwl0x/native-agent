import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AttentionRouter+RequestedResults.swift` | Direct and recovered private helper reports share one checked delivery per run. Requested results and person notifications are acknowledged once filed, for the matter owes its own doors, and are named by what was asked |

extension AttentionRouter {
    func deliverBrief(_ id: UUID, from shelf: ShelfStore) async throws {
        let key = shelf.indexedPath(id)
        if let posting = postingBriefs[key] { return try await posting.value }
        guard !stopped else { throw CancellationError() }
        let posting = Task { try await Self.postBrief(id, from: shelf) }
        postingBriefs[key] = posting
        defer { postingBriefs[key] = nil }
        try await posting.value
    }

    private static func postBrief(_ id: UUID, from shelf: ShelfStore) async throws {
        guard let entry = try shelf.pendingBrief(id), let brief = entry.agentBrief else { return }
        let owner = "bot:" + entry.botId.uuidString
        let name = TurnSecretRedactor.redactDisplayText(brief.name).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let status = entry.runtimeStatus.rawValue + (entry.coverageWords.map { " · " + $0 } ?? "")
            + (!entry.completedWithIncompleteCoverage && entry.conditionMet == nil ? " · uncertain" : "")
        let evidence = entry.uncertainties + [entry.actualReply]
        let report = TurnSecretRedactor.redactText(evidence.filter { !$0.isEmpty }.joined(separator: "\n"))
        let cut = report.count > Happening.showsLimit ? " · excerpt" : ""
        let read = "bot.reply {\"id\":\"\(entry.id.uuidString)\",\"bot_id\":\"\(entry.botId.uuidString)\"}"
        var news = Happening(.returned, subject: owner, door: owner,
            words: "Private helper report from \(name.prefix(60)) · \(status)\(cut) · \(read)",
            once: "helper-brief:" + entry.id.uuidString, peers: entry.sources, whose: [WhoseWords.line("private helper " + name)], shows: report)
        news.taskAccess = brief.access
        try await Attention.postChecked(news, dataRoot: shelf.dataRoot)
        try shelf.acknowledge(readerId: ShelfStore.conditionNotificationReaderID, entryIds: [id])
    }

    public func retryRequestedResults(dataRoot: URL) async throws {
        try Task.checkCancellation()
        let shelf = ShelfStore(dataRoot: dataRoot)
        var failures: [String] = []
        var helpers: [ShelfEntry] = []
        do { helpers = try shelf.pendingConditionNotifications() }
        catch { failures.append("Helper shelf: " + error.localizedDescription) }
        let directory = dataRoot.appendingPathComponent("chat/messages", isDirectory: true).standardizedFileURL
        var paths: [URL] = []
        let dirStamp = SnapshotTailOpLog.fileStamp(directory)
        if let dirStamp, case .present = dirStamp,
           let cached = cachedMessagesDir, cached.url == directory, cached.stamp == dirStamp {
            paths = cached.paths
        } else {
            do {
                let listed = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                paths = listed
                if let dirStamp, case .present = dirStamp, SnapshotTailOpLog.fileStamp(directory) == dirStamp {
                    cachedMessagesDir = (directory, dirStamp, listed)
                } else {
                    cachedMessagesDir = nil
                }
            } catch CocoaError.fileReadNoSuchFile {
                cachedMessagesDir = nil
            } catch {
                cachedMessagesDir = nil
                failures.append("Conversations: " + error.localizedDescription)
            }
        }
        var retained: [URL: ScannedResultFile] = [:]
        for path in paths {
            try Task.checkCancellation()
            let file: ScannedResultFile
            if let previous = scannedResultFiles[path], previous.stamp == ContactThread.regularFileRevision(at: path) {
                file = previous
            } else {
                do {
                    let read = try await StandingTranscripts.saved(at: path)
                    let pending = read.rows.compactMap { row in Self.pendingResult(row).map { (row: row, intent: $0) } }
                    file = ScannedResultFile(stamp: read.stamp, pending: pending)
                } catch {
                    failures.append(path.lastPathComponent + ": " + error.localizedDescription)
                    continue
                }
            }
            retained[path] = file
            var delivered: [[String: JSONValue]] = []
            for (row, intent) in file.pending {
                if Task.isCancelled { break }
                do {
                    try await deliverRequestedResult(row: row, intent: intent)
                    delivered.append(intent)
                } catch { failures.append(path.lastPathComponent + ": " + error.localizedDescription) }
            }
            if !delivered.isEmpty {
                do { try await settle { [delivered] in try await Self.acknowledgeResults(delivered, at: path) } }
                catch { failures.append(path.lastPathComponent + ": " + error.localizedDescription) }
            }
        }
        scannedResultFiles = retained
        for entry in helpers {
            try Task.checkCancellation()
            do {
                if entry.agentBrief != nil {
                    try await deliverBrief(entry.id, from: shelf)
                    continue
                }
                guard let title = entry.conditionNotificationTitle else {
                    throw StandingBotsError.corruptStore("condition notification title unavailable")
                }
                let eventID = "bot_condition:\(entry.id.uuidString)"
                let outcome = try await tell(Matter(
                    id: eventID, form: entry.runtimeStatus == .failed ? .wentWrong : entry.conditionMet == true ? .done : .words, from: "bot_condition",
                    title: TurnSecretRedactor.redactDisplayText(String(title.prefix(160))),
                    summary: TurnSecretRedactor.redactDisplayText(String((entry.conditionMet == nil
                        ? "Couldn't tell whether the condition was met. Open the saved run for its result and any failure."
                        : entry.headline).prefix(500))),
                    open: "page:bots", evidence: [.init(source: "bots/shelf-entries", id: entry.id.uuidString)], requested: true),
                    reach: .person(from: nil), turn: nil)
                try Self.checkDelivery(outcome)
                try shelf.acknowledge(readerId: ShelfStore.conditionNotificationReaderID, entryIds: [entry.id])
            } catch { failures.append(entry.id.uuidString + ": " + error.localizedDescription) }
        }
        try Task.checkCancellation()
        if !failures.isEmpty { throw PersistenceCoreError.ioFailure(failures.joined(separator: "\n")) }
    }

    public func deliverRequestedResult(deliveryID: String, sessionID: String?, opening: String? = nil,
                                       dataRoot: URL) async throws -> Bool {
        guard let sessionID, let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw NSError(domain: "RequestedResult", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Result delivery has no valid conversation."])
        }
        let path = dataRoot.appendingPathComponent("chat/messages/\(safe).jsonl")
        let eventID = "requested-result:" + deliveryID
        for row in try await StandingTranscripts.saved(at: path).rows.reversed() {
            guard case .object(let intent)? = row.facts["resultDelivery"], intent["eventId"] == .string(eventID) else { continue }
            if intent["state"] == .string("delivered") { return true }
            try await deliverRequestedResult(row: row, intent: intent, opening: opening)
            try await settle { try await Self.acknowledgeResults([intent], at: path) }
            return true
        }
        return false
    }

    private static func pendingResult(_ row: HistoryChatMessage) -> [String: JSONValue]? {
        guard row.role == "assistant", case .object(let intent)? = row.facts["resultDelivery"],
              intent["state"] == .string("pending") else { return nil }
        return intent
    }

    private static func checkDelivery(_ outcome: AttentionOutcome) throws {
        let failures = outcome.destinationOutcomes.compactMap { door, verdict -> String? in
            guard case .notDelivered(let reason) = verdict else { return nil }
            return door + ": " + TurnSecretRedactor.redactDisplayText(reason)
        }
        if !failures.isEmpty { throw PersistenceCoreError.ioFailure(failures.sorted().joined(separator: ", ")) }
    }

    private func deliverRequestedResult(row: HistoryChatMessage, intent: [String: JSONValue], opening: String? = nil) async throws {
        guard case .string(let eventID)? = intent["eventId"], eventID.hasPrefix("requested-result:"),
              case .string(let sessionID)? = intent["sessionId"],
              case .string(let runID)? = intent["runId"],
              row.row.savedSession == sessionID, row.savedRunID == runID, let messageID = row.savedMessageID, row.row.hasWords else {
            throw NSError(domain: "RequestedResult", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The saved result delivery intent is invalid."])
        }
        if let door = intent["surface"]?.stringValue, AgentBridgeCompletionRoute.Kind(surface: door)?.announcesItself == true { return }
        let kept = try await ExperienceStore.at(dataRoot).experience(eventID)?.face?.row
        let summary: String
        if let detail = kept?.detail {
            summary = detail
        } else {
            let answer = row.resultWords
            summary = answer.isEmpty ? "Your result is ready." : MemoryTextClip.wholeSentences(answer, limit: 240)
        }
        let asked = intent["asked"]?.stringValue.map { MemoryTextClip.wordClip($0, cap: 80) }
        let outcome = try await tell(Matter(id: eventID, form: .done, from: Self.answer,
            title: asked ?? NotificationDefaults.agentDisplayName(dataRoot: dataRoot), summary: summary,
            open: kept?.open ?? opening.map { "chat:" + $0 } ?? "chat:" + sessionID, evidence: [.init(source: Matter.messages(sessionID), id: messageID)], requested: true),
            reach: .person(from: nil), turn: nil)
        try Self.checkDelivery(outcome)
    }

    private static func acknowledgeResults(_ intents: [[String: JSONValue]], at path: URL) async throws {
        let rewritten = try await DurableFiles.withFileLock(path) { () async throws -> Bool in
            let saved = try await StandingTranscripts.saved(at: path)
            let delivered = Set(intents.compactMap { $0["eventId"]?.stringValue })
            let changes = try saved.rows.compactMap { row -> (over: HistoryChatMessage, now: [String: JSONValue])? in
                guard case .object(var intent)? = row.facts["resultDelivery"], intent["state"] == .string("pending"),
                      let id = intent["eventId"]?.stringValue, delivered.contains(id) else { return nil }
                var fields = try row.opened()
                guard case .object(var metadata)? = fields["metadata"] else { throw CocoaError(.fileReadCorruptFile) }
                intent["state"] = .string("delivered")
                metadata["resultDelivery"] = .object(intent)
                fields["metadata"] = .object(metadata)
                return (row, fields)
            }
            try await saved.note(changes)
            return !changes.isEmpty
        }
        guard rewritten else { return }
        try await ChatSessionIndexFile.recordTranscriptRewrite(
            sessionID: path.deletingPathExtension().lastPathComponent,
            dataRoot: path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(),
            countMessages: StandingTranscripts.count(at:))
    }
}

extension HistoryChatMessage {
    var resultWords: String {
        let cut = facts["workingCommentaryChars"]?.exactIntegerValue
        let answer = ChatResponse.answerOnly(content, workingCommentaryCharacters: cut)
        return TurnSecretRedactor.redactDisplayText(answer).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
