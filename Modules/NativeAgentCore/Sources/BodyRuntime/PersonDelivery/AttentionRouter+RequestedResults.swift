import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AttentionRouter+RequestedResults.swift` | Direct and recovered private helper reports share one checked delivery per run. Requested results and person notifications acknowledge after acceptance |

extension AttentionRouter {
    func deliverBrief(_ id: UUID, from shelf: ShelfStore) async throws {
        let key = shelf.indexedPath(id)
        guard postingBriefs.insert(key).inserted else { return }
        defer { postingBriefs.remove(key) }
        guard let entry = try shelf.pendingBrief(id), let brief = entry.agentBrief else { return }
        let owner = "bot:" + entry.botId.uuidString
        let name = TurnSecretRedactor.redactDisplayText(brief.name).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let status = entry.runtimeStatus.rawValue + (entry.completedWithIncompleteCoverage
            ? " · coverage incomplete" : entry.conditionMet == nil ? " · uncertain" : "")
        let evidence = entry.uncertainties + [entry.actualReply]
        let report = TurnSecretRedactor.redactText(evidence.filter { !$0.isEmpty }.joined(separator: "\n"))
        let cut = report.count > Happening.showsLimit ? " · excerpt" : ""
        let read = "bot.reply {\"id\":\"\(entry.id.uuidString)\",\"bot_id\":\"\(entry.botId.uuidString)\"}"
        var news = Happening(.returned, subject: owner, door: owner,
            words: "Private helper report from \(name.prefix(60)) · \(status)\(cut) · \(read)",
            once: "helper-brief:" + entry.id.uuidString, peers: entry.sources, shows: report)
        news.taskAccess = brief.access
        try await Attention.postChecked(news, dataRoot: shelf.dataRoot)
        try shelf.acknowledge(readerId: ShelfStore.conditionNotificationReaderID, entryIds: [id])
    }

    public func retryRequestedResults(dataRoot: URL) async throws {
        guard !resultScanInFlight else { return }
        resultScanInFlight = true
        defer { resultScanInFlight = false }
        let shelf = ShelfStore(dataRoot: dataRoot)
        var storageFailure: Error?
        var helpers: [ShelfEntry] = []
        do { helpers = try shelf.pendingConditionNotifications() }
        catch { storageFailure = error }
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
                storageFailure = storageFailure ?? error
            }
        }
        var retained: [URL: ScannedResultFile] = [:]
        var deliveries: [(URL, JSONValue, [String: JSONValue])] = []
        for path in paths {
            let previous = scannedResultFiles[path]
            if let previous, previous.stamp == ContactThread.regularFileRevision(at: path) {
                retained[path] = previous
                for item in previous.pending { deliveries.append((path, item.row, item.intent)) }
                continue
            }
            let read: ContactThread.CheckedRows
            do { read = try await ContactThread.readCheckedRows(at: path, after: previous?.stamp) }
            catch {
                nativeLog("requested_result: transcript unavailable, retained for retry: %@", error.localizedDescription)
                storageFailure = storageFailure ?? error
                continue
            }
            var filePending: [(row: JSONValue, intent: [String: JSONValue])] = read.incremental ? (previous?.pending ?? []) : []
            for row in read.rows {
                guard let intent = Self.pendingResult(row) else { continue }
                filePending.append((row, intent))
            }
            for item in filePending { deliveries.append((path, item.row, item.intent)) }
            if let rev = read.newlineRevision {
                retained[path] = ScannedResultFile(stamp: rev, pending: filePending)
            }
        }
        scannedResultFiles = retained
        let total = deliveries.count + helpers.count
        guard total > 0 else {
            resultRetryOffset = 0
            if let storageFailure { throw storageFailure }
            return
        }
        let start = resultRetryOffset % total
        let count = min(3, total)
        var acknowledgements: [(path: URL, intents: [[String: JSONValue]])] = []
        for offset in 0..<count {
            let index = (start + offset) % total
            do {
                if index < deliveries.count {
                    let (path, row, intent) = deliveries[index]
                    if try await deliverRequestedResult(row: row, intent: intent) {
                        if let group = acknowledgements.firstIndex(where: { $0.path == path }) {
                            acknowledgements[group].intents.append(intent)
                        } else {
                            acknowledgements.append((path, [intent]))
                        }
                    }
                } else {
                    let entry = helpers[index - deliveries.count]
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
                        open: "page:bots", evidence: [.init(source: "bots/shelf-entries", id: entry.id.uuidString)]),
                        reach: .person(from: nil), turn: nil)
                    if outcome.deliveryProjection == .accepted {
                        try shelf.acknowledge(readerId: ShelfStore.conditionNotificationReaderID, entryIds: [entry.id])
                    }
                }
            } catch {
                nativeLog("requested_result: delivery remains pending: %@", error.localizedDescription)
            }
        }
        for group in acknowledgements {
            do { try await Self.acknowledgeResults(group.intents, at: group.path) }
            catch { nativeLog("requested_result: delivery remains pending: %@", error.localizedDescription) }
        }
        resultRetryOffset = start + count
        if let storageFailure { throw storageFailure }
    }

    public func deliverRequestedResult(deliveryID: String, sessionID: String?, opening: String? = nil,
                                       dataRoot: URL) async throws -> Bool {
        guard let sessionID, let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw NSError(domain: "RequestedResult", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Result delivery has no valid conversation."])
        }
        let path = dataRoot.appendingPathComponent("chat/messages/\(safe).jsonl")
        let rows = try await DurableFiles.readJSONL(path)
        let eventID = "requested-result:" + deliveryID
        for row in rows.reversed() {
            guard case .object(let fields) = row, case .object(let metadata)? = fields["metadata"],
                  case .object(let intent)? = metadata["resultDelivery"], intent["eventId"] == .string(eventID) else { continue }
            if intent["state"] == .string("delivered") { return true }
            guard try await deliverRequestedResult(row: row, intent: intent, opening: opening) else { return false }
            try await Self.acknowledgeResults([intent], at: path)
            return true
        }
        return false
    }

    private static func pendingResult(_ row: JSONValue) -> [String: JSONValue]? {
        guard case .object(let fields) = row, fields["role"] == .string("assistant"),
              case .object(let metadata)? = fields["metadata"],
              case .object(let intent)? = metadata["resultDelivery"],
              intent["state"] == .string("pending") else { return nil }
        return intent
    }

    private func deliverRequestedResult(row: JSONValue, intent: [String: JSONValue], opening: String? = nil) async throws -> Bool {
        guard case .string(let eventID)? = intent["eventId"], eventID.hasPrefix("requested-result:"),
              case .string(let sessionID)? = intent["sessionId"],
              case .string(let runID)? = intent["runId"],
              case .object(let fields) = row, fields["sessionId"] == .string(sessionID),
              fields["runId"] == .string(runID), case .string(let messageID)? = fields["id"], !messageID.isEmpty,
              case .string(let content)? = fields["content"] else {
            throw NSError(domain: "RequestedResult", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The saved result delivery intent is invalid."])
        }
        let kept = try await ExperienceStore.at(dataRoot).experience(eventID)?.face?.row
        let summary: String
        if let detail = kept?.detail {
            summary = detail
        } else {
            let commentary: Int? = if case .object(let metadata)? = fields["metadata"],
                case .int(let count)? = metadata["workingCommentaryChars"] { Int(count) } else { nil }
            let answer = TurnSecretRedactor.redactDisplayText(ChatResponse.answerOnly(content, workingCommentaryCharacters: commentary))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            summary = answer.isEmpty ? "Your result is ready." : MemoryTextClip.wholeSentences(answer, limit: 240)
        }
        let outcome = try await tell(Matter(id: eventID, form: .done, from: "requested_result", title: "Result ready",
            summary: summary,
            open: kept?.open ?? opening.map { "chat:" + $0 } ?? "chat:" + sessionID, evidence: [.init(source: Matter.messages(sessionID), id: messageID)]),
            reach: .person(from: nil), turn: nil)
        return outcome.deliveryProjection == .accepted
    }

    private static func acknowledgeResults(_ intents: [[String: JSONValue]], at path: URL) async throws {
        let rewritten = try await DurableFiles.withFileLock(path) { () throws -> Bool in
            let raw = try String(contentsOf: path, encoding: .utf8)
            var lines = raw.components(separatedBy: "\n")
            var changed = false
            for index in lines.indices {
                if lines[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let parsed = try JSONValue.parse(Data(lines[index].utf8))
                guard case .object(var row) = parsed else { throw CocoaError(.fileReadCorruptFile) }
                guard case .object(var metadata)? = row["metadata"],
                      case .object(var saved)? = metadata["resultDelivery"],
                      intents.contains(where: { saved["eventId"] == $0["eventId"] }),
                      saved["state"] == .string("pending") else { continue }
                saved["state"] = .string("delivered")
                metadata["resultDelivery"] = .object(saved)
                row["metadata"] = .object(metadata)
                lines[index] = try JSONValue.object(row).serialize(pretty: false)
                changed = true
            }
            if changed {
                try ContactThread.replace(Data(lines.joined(separator: "\n").utf8), to: path)
            }
            return changed
        }
        guard rewritten else { return }
        try await ChatSessionIndexFile.recordTranscriptRewrite(
            sessionID: path.deletingPathExtension().lastPathComponent,
            dataRoot: path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(),
            countMessages: TurnRunner.countJSONLLines(at:))
    }
}
