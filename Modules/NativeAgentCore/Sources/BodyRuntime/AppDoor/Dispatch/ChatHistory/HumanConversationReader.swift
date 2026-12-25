import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `HumanConversationReader.swift` | Checked human transcript reads and opened views |

public enum HumanConversationReader {
    private static let recentRowLimit = 2048
    private static let recentByteLimit = 1024 * 1024
    private static let recentMessageLimit = 128

    @concurrent public static func read(sessionID: String, dataRoot: URL, surface: String? = nil) async throws -> HumanConversationSnapshot {
        try await readSnapshot(sessionID: sessionID, dataRoot: dataRoot, surface: surface)
    }

    @concurrent public static func readForSessionDelivery(sessionID: String, dataRoot: URL) async throws -> ChatToolSessionContext.ReplyRoute? {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionID) != nil,
              let row = try HumanConversationIndex.rows(dataRoot: dataRoot).first(where: { $0["id"]?.stringValue == sessionID }),
              let source = row["source"]?.stringValue else { return nil }
        let surface = ChatThreadKind.surface(transcriptSource: source)
        if surface == "chat" { return .init(surface: surface) }
        let path = try SessionHistoryReader(dataRoot: dataRoot).transcriptPath(for: sessionID, transcriptURL: nil)
        for line in try StandingTranscripts.lines(sessionID, at: path, newest: recentByteLimit).suffix(recentRowLimit).reversed() {
            guard let message = line.message, !message.row.line.isWorkCopy, message.role == "user" else { continue }
            let metadata = try message.opened()["metadata"]?.objectValue ?? [:]
            let envelope = TurnEnvelope.fromPersistedMetadata(metadata["envelope"])
            if metadata["mechanicalKind"] != nil || !(metadata["origin"]?.objectValue ?? [:]).isEmpty
                || envelope?.agent != nil || envelope?.surface.hasSuffix("-bridge") == true { continue }
            guard routeAvailable(envelope) else { return nil }
            return envelope?.replyRoute
        }
        return nil
    }

    private static func replyRow(sessionID: String, dataRoot: URL) throws -> [String: JSONValue]? {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionID) != nil else { return nil }
        return try HumanConversationIndex.rows(dataRoot: dataRoot).first { $0["id"]?.stringValue == sessionID }
    }

    @concurrent private static func readSnapshot(sessionID: String, dataRoot: URL, surface: String?) async throws -> HumanConversationSnapshot {
        guard let row = try replyRow(sessionID: sessionID, dataRoot: dataRoot) else {
            throw AutonomyGateError.toolDenied(reason: "This conversation is unavailable. Open the conversation list again.")
        }
        return try await readSnapshot(sessionID: sessionID, row: row, dataRoot: dataRoot, surface: surface)
    }

    @concurrent static func readSnapshot(sessionID: String, row: [String: JSONValue], dataRoot: URL,
                                         surface: String?) async throws -> HumanConversationSnapshot {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionID) != nil else { throw CocoaError(.fileReadInvalidFileName) }
        let transcript = dataRoot.appendingPathComponent(row["messagesArchivePath"]?.stringValue ?? "chat/messages/\(sessionID).jsonl")
        let parent = transcript.resolvingSymlinksInPath().deletingLastPathComponent()
        guard ["chat/messages", "chat/archive/messages"].contains(where: {
            parent.path == dataRoot.appendingPathComponent($0).resolvingSymlinksInPath().path
        }) else {
            throw NSError(domain: "NativeAgent.ChatHistory", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "That conversation's file is outside the folders conversations live in. Its data was left unchanged."])
        }
        let read = try StandingTranscripts.end(sessionID, at: transcript, newest: recentByteLimit).value
        let tail = read.map { $0.newest(recentByteLimit).suffix(recentRowLimit) }
        var decoded: [HistoryChatMessage?] = []
        var unreadable: [JSONValue] = []
        for (index, line) in (tail ?? []).enumerated() where line.message != nil || line.isUnread {
            if line.message?.row.line.isWorkCopy == true { continue }
            decoded.append(line.message)
            guard line.message == nil, let fault = line.fault else { continue }
            let reason = switch fault.kind {
            case .unreadable: "invalid_utf8"
            case .empty, .blank, .malformed, .loose: "invalid_json_object"
            case .misshapen: line.row?.row.line.provenanceFailure ?? "missing_message_id_role_or_content"
            }
            unreadable.append(.object([
                "physical_row_in_tail": .int(Int64(index + 1)), "message_id": line.savedID.map(JSONValue.string) ?? .null,
                "reason": .string(reason), "sha256": .string(fault.digest)]))
        }
        let gaps = unreadable.count
        let intactRecentMessages = decoded.reversed().prefix { $0 != nil }.compactMap { $0 }
            .filter { ["user", "assistant"].contains($0.role) }.count
        let windowLimited = read.map { !$0.isWhole || (tail?.count ?? 0) < $0.lines.count } ?? false
        let visible = Array(decoded.compactMap { $0 }.filter { ["user", "assistant"].contains($0.role) }.suffix(recentMessageLimit))
        let messagesLimited = visible.count < recentMessageLimit && windowLimited
        let complete = tail != nil && gaps == 0 && !messagesLimited
        let lastID = decoded.last.flatMap { $0 }?.savedMessageID
        let missing = tail == nil ? "transcript_missing" : "not_in_recent_tail"
        var unavailable: [String: String] = [:]
        if tail == nil { unavailable["messages"] = missing }
        else if gaps > 0 { unavailable["messages"] = "unreadable_tail_rows" }
        else if messagesLimited { unavailable["messages"] = "recent_window_limit" }
        if lastID == nil { unavailable["last_message_id"] = decoded.isEmpty ? missing : "last_row_unreadable" }
        var latestUserID: String?
        var route: TurnEnvelope?
        var routeGap = missing
        for row in decoded.reversed() {
            guard let message = row else { routeGap = "later_row_unreadable"; break }
            guard message.role == "user" else { continue }
            let metadata = try message.opened()["metadata"]?.objectValue ?? [:]
            let candidate = TurnEnvelope.fromPersistedMetadata(metadata["envelope"])
            if let surface, let candidate, candidate.surface != surface { continue }
            latestUserID = message.savedMessageID
            routeGap = "latest_user_route_unavailable"
            if metadata["mechanicalKind"] == nil, (metadata["origin"]?.objectValue ?? [:]).isEmpty,
               let candidate, candidate.agent == nil,
               ["chat", "telegram", "slack", "ios"].contains(candidate.surface), routeAvailable(candidate) {
                route = candidate
            }
            break
        }
        if latestUserID == nil { unavailable["latest_user_message_id"] = routeGap }
        if route == nil { unavailable["route"] = routeGap }
        let recentRead: JSONValue = .object([
            "byte_limit": .int(Int64(recentByteLimit)), "row_limit": .int(Int64(recentRowLimit)),
            "bytes_read": read.map { JSONValue.int(Int64(min(recentByteLimit, $0.bytes))) } ?? .null,
            "physical_rows_read": tail.map { JSONValue.int(Int64($0.count)) } ?? .null,
            "unreadable_rows": tail == nil ? .null : .int(Int64(gaps)),
            "unreadable_row_details": tail == nil ? .null : .array(unreadable)])
        let generation = ChatSessionIndexFile.transcriptGeneration(in: row).map(String.init)
        return .init(sessionID: sessionID, title: row["title"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? "Conversation",
                     source: row["source"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }), revision: generation.flatMap { generation in lastID
                         .map { generation + ":" + $0 } }, sourceRevision: generation,
                     lastMessageID: lastID, latestUserMessageID: latestUserID, route: route, messages: visible, complete: complete,
                     intactRecentMessages: intactRecentMessages,
                     unavailableFields: unavailable, recentRead: recentRead)
    }
    @concurrent public static func open(turn: Turn, sessionID id: String, limit: Int?, dataRoot: URL) async -> JSONValue {
        let limit = min(recentMessageLimit, max(1, limit ?? 8))
        do {
            let snapshot = try await read(sessionID: id, dataRoot: dataRoot)
            return try open(turn: turn, snapshot: snapshot, limit: limit, dataRoot: dataRoot)
        } catch { return ChatToolOutcome.failure(error: error, tool: "app") }
    }

    static func open(turn: Turn, snapshot: HumanConversationSnapshot, limit: Int, dataRoot: URL) throws -> JSONValue {
        let id = snapshot.sessionID
        let current = turn.verifiedSessionID == id
        let replyResolvable = try replyRow(sessionID: id, dataRoot: dataRoot) != nil
        let canReply = replyResolvable && !current && snapshot.complete && snapshot.lastMessageID != nil && routeAvailable(snapshot.route)
        let complete = snapshot.complete || snapshot.intactRecentMessages >= limit
        var unavailable = snapshot.unavailableFields
        if complete { unavailable.removeValue(forKey: "messages") }
        var untrusted = false
        let rows = try snapshot.messages.suffix(limit).map {
            ContactThread.Line(try $0.opened(), role: $0.role, text: $0.content, timestamp: $0.timestamp)
        }
        let projected = ContactThread.project(rows)
        let trust = PeerTrust.read(projected.compactMap(\.speakers.first), dataRoot: dataRoot)
        let messages = projected.map { line -> JSONValue in
            var value: [String: JSONValue] = ["role": .string(line.role), "text": .string(String(line.text.prefix(6000))),
                "timestamp": line.timestamp.map(JSONValue.string) ?? .null, "message_id": line.id.isEmpty ? .null : .string(line.id),
                "stamp": line.stamp.json,
                "truncated": .bool(line.text.count > 6000)]
            value["send"] = line.sendID.map(JSONValue.string)
            if line.role == "assistant" {
                value["based_on"] = ConversationReader.basedOn(line.metadata, dataRoot: dataRoot)
            }
            if let speaker = line.speakers.first {
                let principal = trust.principal(speaker)
                let trusted = trust.ownerTrusts(principal)
                let bridged = line.role == "user" && ((line.metadata["origin"]?.objectValue ?? [:])["surface"]?.stringValue.flatMap({ $0.isEmpty
                    ? nil : $0 })?.hasSuffix("-bridge") == true
                    || TurnEnvelope.fromPersistedMetadata(line.metadata["envelope"])?.surface.hasSuffix("-bridge") == true)
                if bridged { value["agent_id"] = .string(principal) }
                value["untrusted_remote_data"] = .bool(!trusted)
                untrusted = untrusted || !trusted
            }
            return .object(value)
        }
        var result: [String: JSONValue] = ["status": .string(complete ? "ok" : (snapshot.messages.isEmpty ? "unavailable" : "partial")),
            "session_id": .string(id), "title": .string(snapshot.title),
            "surface": snapshot.source.map { JSONValue.string(ChatThreadKind.surface(transcriptSource: $0)) } ?? .null,
            "revision": snapshot.revision.map(JSONValue.string) ?? .null,
            "source_revision": snapshot.sourceRevision.map(JSONValue.string) ?? .null,
            "last_message_id": snapshot.lastMessageID.map(JSONValue.string) ?? .null,
            "latest_user_message_id": snapshot.latestUserMessageID.map(JSONValue.string) ?? .null,
            "unavailable_fields": .object(unavailable.mapValues(JSONValue.string)),
            "recent_read": snapshot.recentRead,
            "reply_available": .bool(canReply),
            "reply_kind": .string(current ? "current_turn" : (canReply ? "saved_route" : "unavailable")),
            "messages": .array(messages), "coverage": .string(complete ? "recent_transcript" : "incomplete_transcript"),
            "note": .string(!complete && snapshot.messages.isEmpty
                ? "Recent history is unavailable; see unavailable_fields. Nothing was sent."
                : current ? "This is your active conversation. Answer normally here; no extra send is needed."
                : canReply ? "Reply returns to the exact human conversation and its recorded destination."
                : "History is available, but a current exact reply route is not proven. Nothing was sent.")]
        if untrusted { result["untrusted_remote_data"] = .bool(true) }
        return .object(result)
    }
    public static func routeAvailable(_ envelope: TurnEnvelope?) -> Bool {
        guard let envelope else { return false }
        let route = envelope.replyRoute
        switch envelope.surface {
        case "chat": return true
        case "telegram":
            guard let destination = route.destinationId, Int(destination) != nil else { return false }
            return route.threadId == nil || Int(route.threadId!) != nil
        case "slack": return route.destinationId?.isEmpty == false
        case "ios":
            return route.sourceKey.map(AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey) == true
        default: return false
        }
    }
}
