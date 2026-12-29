import Foundation
import MindCore
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MessageDelivery.swift` | Bind a saved message to the turn that took it, finish interrupted deliveries from the reader's checkpoint and resolve replays under the transcript lock |

enum MessageDelivery {
    enum Taken: TurnPart { static let unset = false }
    static let key = ExchangeLineage.Receipt.key

    static func answering(_ held: InHand?) -> Experience.Ref? {
        guard let held, !held.outside, held.through == nil else { return nil }
        let id: String?
        switch held.kind {
        case .item: id = held.start?.block
        case .message, .words: id = held.message
        default: return nil
        }
        guard let id, !id.isEmpty else { return nil }
        return .init(source: DeskWaitRow.answering, id: id)
    }

    static func reader(of row: HistoryChatMessage) throws -> TurnAdmission.Steered? {
        guard row.facts[key] != nil else { return nil }
        guard let receipt = ExchangeLineage.Receipt(row.facts), let session = row.row.savedSession else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return .init(sessionID: session, turnID: receipt.turn, runID: receipt.run, requestID: receipt.request, context: receipt.context)
    }

    static func receipt(turn: String, run: String, request: String? = nil, context: String? = nil, confirmed: Date? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["turn": .string(turn), "run": .string(run)]
        fields["request"] = request.map(JSONValue.string)
        fields["context"] = context.map(JSONValue.string)
        fields["confirmed"] = confirmed.map { .string(NativeTimestampFormat.fractionalZulu($0)) }
        return .object(fields)
    }

    static func joined(_ row: HistoryChatMessage, root: URL) throws -> TurnAdmission.Steered? {
        guard let session = row.row.savedSession, let run = row.savedRunID else { return nil }
        if let binding = try reader(of: row) { return binding.runID == run ? nil : binding }
        for id in try TurnCheckpoint.turnIds(dataRoot: root, sessionId: session) {
            guard let held = try TurnCheckpoint.read(dataRoot: root, sessionId: session, turnId: id),
                  held.pendingMessageRuns?.contains(run) == true else { continue }
            return .init(sessionID: session, turnID: id, runID: held.runId, requestID: held.replyRoute["correlationId"]?.stringValue,
                         context: held.replyRoute["threadId"]?.stringValue)
        }
        return nil
    }

    private static func unique(_ id: String, in rows: [HistoryChatMessage]) throws -> HistoryChatMessage? {
        var matches = rows.lazy.filter { $0.savedMessageID == id }.makeIterator()
        guard let row = matches.next() else { return nil }
        guard matches.next() == nil else { throw CocoaError(.fileReadCorruptFile) }
        return row
    }

    static func replay(_ id: String, words: String, in session: String, root: URL) async throws -> TurnRunner.ArrivalStands? {
        let path = DataRootPaths.liveTranscript(try TurnRunner.resolveSessionId(session), in: root)
        return try await DurableFiles.withFileLock(path) {
            let saved = try await StandingTranscripts.saved(at: path)
            guard let row = try unique(id, in: saved.rows) else { return nil }
            guard row.role == "user", row.row.savedSession == session,
                  row.says(words) || row.says(words.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw ChatOrchestrationError.underlying("This message’s identity already has different words.")
            }
            return try standing(row, among: saved.rows, root: root)
        }
    }

    static func standing(_ row: HistoryChatMessage, among rows: [HistoryChatMessage], root: URL) throws -> TurnRunner.ArrivalStands? {
        if let reader = try reader(of: row) { return .init(turnID: reader.turnID) }
        guard let run = row.savedRunID, let session = row.row.savedSession else { throw CocoaError(.fileReadCorruptFile) }
        var waiting = ChatCancelFlag.inFlightRunIDs().contains(run)
        if let other = rows.first(where: { $0.role != "user" && $0.savedRunID == run }) {
            return .init(turnID: other.facts["turnTraceId"]?.stringValue)
        }
        for id in try TurnCheckpoint.turnIds(dataRoot: root, sessionId: session) {
            guard let saved = try TurnCheckpoint.read(dataRoot: root, sessionId: session, turnId: id) else { continue }
            if saved.pendingMessageRuns?.contains(run) == true { return .init(turnID: id) }
            if saved.runId == run || saved.log?.contains(where: {
                $0.objectValue?["arrival"]?.objectValue?["run"] == .string(run)
            }) == true { waiting = true }
        }
        return waiting ? .init(turnID: nil) : nil
    }

    static func savedAnswer(_ binding: TurnAdmission.Steered, root: URL) async throws -> (id: String?, completedWords: Bool) {
        let session = binding.sessionID, turn = binding.turnID
        let path = DataRootPaths.liveTranscript(session, in: root)
        return try await DurableFiles.withFileLock(path) { () async throws -> (String?, Bool) in
            let saved = try await StandingTranscripts.saved(at: path)
            let rows = saved.rows.filter {
                $0.role == "assistant" && $0.savedRunID == binding.runID && $0.facts["turnTraceId"] == .string(turn)
            }
            guard let row = rows.first else { return (nil, false) }
            let fields = try row.opened()
            guard rows.count == 1, let metadata = fields["metadata"]?.objectValue else { throw CocoaError(.fileReadCorruptFile) }
            let reply = try MacChatTurnTranscriptProofReader.terminalReply(fields, metadata: metadata, sessionId: session)
            guard reply.proof == .completed || reply.proof == .waitingOnPerson else { return (nil, false) }
            return (row.savedMessageID, reply.proof == .completed && reply.content?.trimmedNonEmpty != nil)
        }
    }

    @concurrent static func follow(_ message: String, in session: String, after: String?, root: URL,
                                   recovery: AbandonedTurnReconciliation) async throws -> FaceActReply {
        guard try TurnRunner.resolveSessionId(session) == session, UUID(uuidString: message) != nil else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let path = DataRootPaths.liveTranscript(session, in: root)
        let (signals, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let center = NotificationCenter.default
        let flights = center.observeSynchronously(for: ChatCancelFlag.InFlightDidChange.self) { wake.yield() }
        let restored = center.observeSynchronously(for: AbandonedTurnReconciliation.RecoveryChanged.self) { wake.yield() }
        let rows = center.observeSynchronously(for: ChatTranscriptDidChange.self) { change in
            if change.sessionID == session { wake.yield() }
        }
        defer {
            center.removeObserver(flights)
            center.removeObserver(rows)
            center.removeObserver(restored)
            wake.finish()
        }
        var held: TurnAdmission.Steered?
        wake.yield()
        for await _ in signals {
            try Task.checkCancellation()
            let recovering = await recovery.recovering(session)
            let live = ChatCancelFlag.inFlightTurns(dataRoot: root).filter { $0.sessionId == session }
            if held == nil {
                let row = try await DurableFiles.withFileLock(path) {
                    let saved = try await StandingTranscripts.saved(at: path)
                    guard let row = try unique(message, in: saved.rows),
                          row.role == "user", row.row.savedSession == session else { throw CocoaError(.fileReadCorruptFile) }
                    return row
                }
                held = try reader(of: row)
                if held == nil {
                    if live.contains(where: { $0.runId == row.savedRunID }) { continue }
                    held = try joined(row, root: root)
                }
            }
            guard let binding = held else {
                if recovering { continue }
                return .messageTurn(nil, end: .outcomeUnknown)
            }
            let turn = binding.turnID
            if after != turn { return .messageTurn(turn, end: nil) }
            if live.contains(where: { $0.turnId == turn && $0.runId == binding.runID }) { continue }
            let evidence = try await TurnTracePersistLane(dataRootOverride: root).terminalEvidence(forTurn: turn, acceptedAt: nil)
            if !evidence.hasTerminal, recovering { continue }
            let phase: TurnPresentationPhase = switch evidence.state {
            case .completed: .completed
            case .waiting: .waitingOnPerson
            case .stopped: .canceled
            case .failed: .failed
            case .interrupted, nil: .outcomeUnknown
            }
            guard phase == .completed || phase == .waitingOnPerson else { return .messageTurn(turn, end: phase) }
            do {
                let answer = try await savedAnswer(binding, root: root).id
                return .messageTurn(turn, end: phase, answer: answer)
            } catch {
                return .messageTurn(turn, end: phase, issue: "I couldn’t read the saved answer. " + error.localizedDescription)
            }
        }
        throw CancellationError()
    }

    static func take(_ turn: Turn, in session: String) async throws {
        guard let id = turn.rows.pinnedUserMessageID else { return }
        try await bind([turn.run: id], session: session, root: turn.dataRoot, turn: turn.id, run: turn.run,
                       access: turn.fileAccessCeiling, request: nil)
    }

    private static func hasMacInput(_ checkpoint: TurnCheckpoint) -> Bool {
        checkpoint.surface == "chat" && checkpoint.capabilityProfile == "mac"
            && checkpoint.hiddenInput == nil && checkpoint.replacementAssistantMessageID == nil
    }

    static func unboundInput(_ checkpoint: TurnCheckpoint, among rows: [HistoryChatMessage],
                             unread: (any Error)? = nil) throws -> (id: String, waiting: Bool)? {
        guard hasMacInput(checkpoint) else { return nil }
        let matching = rows.filter { $0.savedRunID == checkpoint.runId }
        let inputs = matching.filter { $0.role == "user" }
        guard let row = inputs.first else {
            if let unread { throw unread }
            return nil
        }
        guard inputs.count == 1, row.row.savedSession == checkpoint.sessionId, let id = row.savedMessageID else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let held = try reader(of: row) {
            guard held.turnID == checkpoint.turnId, held.runID == checkpoint.runId else { throw CocoaError(.fileReadCorruptFile) }
            return nil
        }
        let untouched = matching.count == 1 && checkpoint.log == nil && checkpoint.keptProse.isEmpty
            && checkpoint.runningStep == nil && !checkpoint.deliveryPending
        return (id, untouched && row.facts["awaitingConsumption"] == .bool(true))
    }

    static func prepare(_ checkpoint: TurnCheckpoint, root: URL) async throws -> Bool {
        let session = checkpoint.sessionId
        for id in try TurnCheckpoint.turnIds(dataRoot: root, sessionId: session) where id != checkpoint.turnId {
            if let other = try TurnCheckpoint.read(dataRoot: root, sessionId: session, turnId: id),
               other.pendingMessageRuns?.contains(checkpoint.runId) == true {
                throw ChatOrchestrationError.underlying("The turn that took this message still holds its delivery receipt.")
            }
        }
        if checkpoint.pendingMessageRuns != nil {
            try await finish(checkpoint, root: root)
            guard var current = try TurnCheckpoint.read(dataRoot: root, sessionId: session, turnId: checkpoint.turnId),
                  current.updatedAt == checkpoint.updatedAt else { throw CocoaError(.fileReadCorruptFile) }
            current.pendingMessageRuns = nil
            current.messagesConfirmedAt = nil
            try current.write(dataRoot: root)
        }
        guard hasMacInput(checkpoint) else { return false }
        let path = DataRootPaths.liveTranscript(session, in: root)
        return try await DurableFiles.withFileLock(path) {
            let saved = try await StandingTranscripts.saved(at: path)
            return try unboundInput(checkpoint, among: saved.rows, unread: saved.cardMayBeUnread)?.waiting == true
        }
    }

    static func finish(_ reader: TurnCheckpoint, root: URL) async throws {
        guard let pending = reader.pendingMessageRuns, !pending.isEmpty else { return }
        var arrivals: [String: String] = [:]
        var messages: [String: String] = [:]
        var old: Set<String> = []
        for entry in reader.log ?? [] {
            guard let fields = entry.objectValue?["arrival"]?.objectValue, let run = fields["run"]?.stringValue,
                  pending.contains(run) else { continue }
            guard let id = fields["turn"]?.stringValue, id != reader.turnId, run != reader.runId,
                  fields["attentionBatch"] == nil, arrivals.updateValue(id, forKey: run) == nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if fields["hidden"] == nil { old.insert(run) }
            if fields["hidden"] != .bool(true) { messages[run] = fields["messageID"]?.stringValue ?? "" }
        }
        guard arrivals.count == pending.count else { throw CocoaError(.fileReadCorruptFile) }
        try await bind(messages, session: reader.sessionId, root: root, turn: reader.turnId, run: reader.runId,
                       access: reader.fileAccessCeiling ?? .init(reader.fileAccess),
                       request: reader.replyRoute["correlationId"]?.stringValue, context: reader.replyRoute["threadId"]?.stringValue,
                       optional: old, confirmed: reader.messagesConfirmedAt, preceding: reader.keptProse)
        for (run, id) in arrivals {
            iCloudBridge.noteJoined(run, to: reader.runId, dataRoot: root)
            if let arrival = try TurnCheckpoint.read(dataRoot: root, sessionId: reader.sessionId, turnId: id) {
                guard arrival.runId == run else { throw CocoaError(.fileReadCorruptFile) }
                try arrival.remove(dataRoot: root)
            }
        }
    }

    private static func bind(_ messages: [String: String], session: String, root: URL, turn: String, run: String,
                             access: ICloudChatFileAccessPolicy.Ceiling, request: String?, context: String? = nil,
                             optional: Set<String> = [], confirmed: Date? = nil, preceding: String? = nil) async throws {
        guard !messages.isEmpty else { return }
        let path = DataRootPaths.liveTranscript(session, in: root)
        let changed = try await DurableFiles.withFileLock(path) {
            let saved = try await StandingTranscripts.saved(at: path)
            var changes: [(over: HistoryChatMessage, now: [String: JSONValue])] = []
            let unidentified = ChatOrchestrationError.underlying("I couldn’t identify the saved message that reached this turn.")
            var remaining = messages
            var joinedAfter: JSONValue?
            var joined: [ExperienceStore.Write] = []
            for row in saved.rows where row.role == "user" && row.row.savedSession == session {
                guard let source = row.savedRunID, messages[source] != nil else { continue }
                guard let message = remaining.removeValue(forKey: source), message.isEmpty || row.savedMessageID == message else { throw unidentified }
                let held = try reader(of: row)
                if let held, held.turnID != turn || held.runID != run { throw CocoaError(.fileReadCorruptFile) }
                if held != nil, source == run { continue }
                var fields = try row.opened()
                if source != run, let author = MessageAttribution.recorded(in: row.facts), author.isCorrespondent,
                   let id = row.savedMessageID, let words = row.directWords {
                    var evidence = [TurnRunner.transcriptRef(session, id), Experience.Ref(source: "conversation", id: session),
                                    Experience.Ref(source: "door", id: author.relay.surface)]
                    if author.speaker == .owner, let link = answering(InHand.recorded(in: fields["metadata"]?.objectValue)) { evidence.append(link) }
                    var heard = Experience(id: ExperienceStore.joinedMessagePrefix + source, kind: .heard, evidence: evidence,
                        face: TurnRunner.face(words, [], from: author.heardFrom), steeredBy: row.row.line.steeredBy)
                    heard.attribution = author
                    heard.heardAccess = access
                    joined.append(.begin(heard, once: true))
                }
                if held != nil { continue }
                guard fields["metadata"] == nil || fields["metadata"]?.objectValue != nil else { throw CocoaError(.fileReadCorruptFile) }
                var metadata = fields["metadata"]?.objectValue ?? [:]
                metadata[key] = receipt(turn: turn, run: run, request: request, context: context, confirmed: confirmed)
                if let preceding, row.row.savedSource == "ios" {
                    if joinedAfter == nil {
                        joinedAfter = try .fromEncodable(SpokenPosition(through: TurnSecretRedactor.redactText(preceding)))
                    }
                    metadata["joinedAfter"] = joinedAfter
                }
                metadata["awaitingConsumption"] = nil
                fields["metadata"] = .object(metadata)
                changes.append((row, fields))
            }
            guard remaining.isEmpty || saved.cardMayBeUnread == nil && remaining.keys.allSatisfy(optional.contains) else { throw unidentified }
            try await saved.note(changes)
            if !joined.isEmpty { ExperienceStore.record(root, turn, joined) }
            return !changes.isEmpty
        }
        if changed { NotificationCenter.default.post(ChatTranscriptDidChange(sessionID: session), subject: session as NSString) }
    }
}
