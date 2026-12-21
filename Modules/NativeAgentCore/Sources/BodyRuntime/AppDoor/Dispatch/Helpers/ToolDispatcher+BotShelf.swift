import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
// Blueprint: | `ToolDispatcher+BotShelf.swift` | Read and export retained helper work |

extension ToolDispatcher {
    private func shelfSave(turn: Turn, invocation: ChatToolInvocation, _ artifacts: [BotArtifact], folder: String, surface: String,
        writeStarted: inout Bool) async throws -> (
        receipt: JSONValue, needs: [JSONValue]) {
        let anywhere = try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed
        var rows: [JSONValue] = []
        var needs: [JSONValue] = []
        for (index, artifact) in artifacts.enumerated() {
            let name = URL(fileURLWithPath: artifact.name).lastPathComponent
            var row: [String: JSONValue] = ["index": .int(Int64(index)), "name": .string(artifact.name)]
            defer { rows.append(.object(row)) }
            do {
                guard artifact.path.isEmpty else {
                    row["status"] = .string("referenced"); row["path"] = .string(artifact.path)
                    continue
                }
                guard let encoded = artifact.base64, let data = Data(base64Encoded: encoded),
                      !["", ".", "..", "/"].contains(name) else {
                    row["status"] = .string("unavailable"); row["detail"] = .string("No saved file content.")
                    continue
                }
                let target = (folder as NSString).appendingPathComponent(name)
                row["requestedPath"] = .string(target)
                let url: URL
                if anywhere {
                    url = NativeAgentWorkspaceRoot.resolveFileMutationPath(target, dataRoot: dataRoot)
                } else {
                    do { url = try await resolveTrustedFilePath(turn: turn, target, write: true) }
                    catch {
                        if let need = fileOpsNeedEnvelope(invocation: invocation, tool: "shelf_entry", mode: .write, path: target, error: error) {
                            needs.append(need)
                            if let cardID = need.objectValue?["card_id"] { row["card_id"] = cardID }
                        }
                        throw error
                    }
                }
                guard !connectorPathIsSensitiveData(url.resolvingSymlinksInPath(), dataRoot: dataRoot, turn: turn) else {
                    throw StandingBotsError.invalidValue("""
                        This item's save_to is inside the app's protected data (credentials, pairing, Trust policy). Choose a folder outside it, \
                        such as one in the workspace.
                        """)
                }
                row["path"] = .string(url.path)
                guard !FileManager.default.fileExists(atPath: url.path) else {
                    row["status"] = .string("exists"); row["detail"] = .string("A file is already there and was not replaced. Pass another save_to folder.")
                    continue
                }
                writeStarted = true
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .withoutOverwriting)
                row["status"] = .string("saved"); row["byte_size"] = .int(Int64(data.count))
            } catch {
                row["status"] = .string("failed")
                row["error"] = .string(error.localizedDescription)
            }
        }
        let incomplete = rows.contains { row in
            guard case .object(let fields) = row else { return true }
            return fields["status"] != .string("saved") && fields["status"] != .string("referenced")
        }
        return (.object(["status": .string(incomplete ? "partial" : "ok"), "files": .array(rows)]), needs)
    }

    func standingBotShelfEntry(turn: Turn, invocation: ChatToolInvocation, args: ShelfEntryArgs, definitions: BotDefinitionStore,
        shelf: ShelfStore, surface: String, progress: BotCallProgress) async throws -> JSONValue {
        let markRead = args.markRead ?? true
        let savedEntry: ShelfEntry
        if let id = args.id {
            let entryID = try botID(id)
            let landed: ShelfEntry?
            do { landed = try shelf.entry(entryID) }
            catch StandingBotsError.notFound { landed = nil }
            if let owner = args.botID, landed == nil {
                let presence = try BotRunQueue(dataRoot: dataRoot).presence(bot: try botID(owner), requestID: entryID)
                switch presence {
                case .queued, .running:
                    return .object(["status": .string("running"), "id": .string(entryID.uuidString),
                        "detail": .string("Run \(entryID.uuidString) is \(presence == .queued ? "queued" : "still running") and not on the shelf yet; "
                            + "its result returns to the asking conversation when it lands. This does not start or repeat a run.")])
                case .absent:
                    if let detail = try BotRunQueue(dataRoot: dataRoot).refusal(bot: botID(owner), requestID: entryID) {
                        return .object(["status": .string("refused"), "effects": .string("none"),
                            "id": .string(entryID.uuidString), "terminal": .bool(true), "detail": .string(detail)])
                    }
                }
            }
            guard let landed else { throw StandingBotsError.notFound(entryID) }
            savedEntry = landed
            if let expected = args.botID, savedEntry.botId != (try botID(expected)) {
                throw StandingBotsError.invalidValue(
                    "This shelf entry belongs to a different bot. Use the exact message_id returned by the selected bot.")
            }
        } else {
            let selected = try definitions.get(botReference(args.botID, definitions: definitions, dataRoot: dataRoot))
            guard let latest = try shelf.latestReply(bot: selected.id) else {
                return .object(["status": .string("empty"), "agent_name": .string(selected.name),
                    "session_id": .string(selected.sessionID),
                    "detail": .string("No settled reply yet. This does not start or repeat a run.")])
            }
            savedEntry = latest
        }
        let entry = savedEntry
        for source in entry.sources ?? [] { turn.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
        var result = try botJSON(entry)
        var saved: JSONValue?
        var needs: [JSONValue] = []
        if let folder = args.saveTo {
            let exported = try await shelfSave(turn: turn, invocation: invocation, entry.artifacts ?? [], folder: botString(folder,
                        field: "save_to"), surface: surface, writeStarted: &progress.writeStarted)
            saved = exported.receipt
            needs = exported.needs
        }
        if case .object(var fields) = result {
            fields["status"] = saved?.objectValue?["status"] ?? .string("ok")
            fields["answer"] = .string(entry.actualReply)
            fields["run_status"] = .string(entry.runtimeStatus.rawValue)
            fields["status_detail"] = entry.statusDetail.map(JSONValue.string) ?? .null
            if let name = try? definitions.get(entry.botId).name {
                fields["agent_name"] = .string(name)
            }
            if let saved { fields["saved"] = saved }
            if !needs.isEmpty { fields[InlineInteractionWire.needsKey] = .array(needs) }
            applyBotShelfProvenance(sources: entry.sources ?? [], turn: turn, fields: &fields)
            result = .object(fields)
        }
        if markRead {
            progress.writeStarted = true
            do {
                try shelf.acknowledge(readerId: Self.standingBotReaderID, entryIds: [entry.id])
            } catch {
                guard case .object(var fields) = result else { throw error }
                fields["status"] = .string("partial")
                fields["acknowledgeError"] = .string(error.localizedDescription)
                return .object(fields)
            }
        }
        return result
    }

    func standingBotContactRead(turn: Turn, invocation: ChatToolInvocation, args: ShelfReadArgs,
        definitions: BotDefinitionStore) async throws -> JSONValue? {
        guard let reference = args.id, let door = invocation.appDoor,
              case .contact(let contact) = try botCorrespondent(reference, definitions: definitions, dataRoot: dataRoot) else { return nil }
        let name = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        var read: [String: JSONValue] = ["agent": .string(contact)]
        read["limit"] = args.limit.map { .int(Int64($0)) }
        let shelfOnly = [("since", args.since != nil), ("topic", args.topic != nil), ("offset", (args.offset ?? 0) > 0),
            ("cursor", args.cursor != nil), ("include_read", args.includeRead == false), ("mark_read", args.markRead == true),
            ("sort", args.sort.map { ReadOrder($0) != .newest } ?? false)].filter { $0.1 }.map { $0.0 }
        guard shelfOnly.isEmpty else {
            throw ToolFailureError("""
                \(name) is an agent contact, not a helper. \(shelfOnly.joined(separator: ", ")) select among a helper's saved replies, which a \
                contact's conversation does not have; read its conversation with agent.read. Nothing ran.
                """, argumentPath: "$." + shelfOnly[0], accepted: "id, limit and a newest-first sort when id names an agent contact.",
                effects: .none, nextCall: ToolFailureError.call("app", ["action": .string("agent.read"), "args": .object(read)]),
                recovery: .correctArguments)
        }
        let receipt = try await door.perform("app", ["action": .string("agent.read"), "args": .object(read)], turn, invocation)
        guard case .object(var fields) = CanonicalToolNameDispatcher.actionResult(receipt, action: "agent.read") else { return receipt }
        fields["read_as"] = .string("""
            \(name) is an agent contact, not a helper, so this is its conversation as agent.read reads it; a helper's saved replies are not \
            involved.
            """)
        return .object(fields)
    }

    func standingBotShelfRead(turn: Turn, args: ShelfReadArgs, definitions: BotDefinitionStore, shelf: ShelfStore,
        progress: BotCallProgress) throws -> JSONValue {
        let bot = try args.id.map { try botReference($0, definitions: definitions, dataRoot: dataRoot) }
        let since = try args.since.map { value in
            let text = try botString(value, field: "since")
            let day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"; day.isLenient = false
            guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) ?? (text.count == 10 ? day.date(from: text) : nil) else {
                throw StandingBotsError.invalidValue("since must be YYYY-MM-DD (local day) or an ISO 8601 time with time zone")
            }
            return date
        }
        let topic = args.topic
        let cursor = try args.cursor.map { try botString($0, field: "cursor") }
        let limit = args.limit ?? 20
        let offset = args.offset ?? 0
        guard offset >= 0, cursor == nil || args.offset == nil else {
            throw botArgumentError("Use a nonnegative offset or a cursor, not both.", field: "offset",
                accepted: "A nonnegative integer without cursor.")
        }
        let sort = try args.sort.map { try botString($0, field: "sort") }
        let unread = sort == "oldest_unread"
        if let sort, !unread, ReadOrder(sort) == nil {
            throw botArgumentError("Unknown reply sort.", field: "sort", accepted: "newest_first, oldest_first, oldest_unread, or another spelling of newest or oldest first.")
        }
        let includeRead = args.includeRead ?? !unread
        guard !unread || !includeRead else {
            throw botArgumentError("oldest_unread selects unread replies; include_read true conflicts with it.", field: "include_read",
                accepted: "false or omitted with oldest_unread.")
        }
        let newestFirst = !unread && sort.flatMap(ReadOrder.init) != .oldest
        let markRead = args.markRead ?? false
        let page = try shelf.shelfRead(bot: bot, since: since, topic: topic, limit: limit,
                                      cursor: cursor, readerId: includeRead ? nil : Self.standingBotReaderID,
                                      newestFirst: newestFirst, offset: offset)
        let agentNames = Dictionary(try definitions.list(includeDeleted: true).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var shortenedChange = false
        let rows: [JSONValue] = try zip(page.rows, page.entries).map { row, entry in
            shortenedChange = shortenedChange || entry.changedSinceLastGood.count > 240
            var fields: [String: JSONValue] = [
                "id": .string(row.id.uuidString), "bot": .string(row.botId.uuidString),
                "agent_name": agentNames[row.botId].map(JSONValue.string) ?? .null,
                "runAt": try botJSON(row.runAt), "headline": .string(row.headline),
                "status": .string(entry.runtimeStatus.rawValue),
                "session_id": .string(entry.sessionID ?? "bot-" + entry.botId.uuidString.lowercased()),
                "changedSinceLastGood": .string(String(entry.changedSinceLastGood.prefix(240))),
            ]
            if entry.completedWithIncompleteCoverage { fields["runHealth"] = .string(entry.runHealth.rawValue) }
            return .object(fields)
        }
        var resultFields: [String: JSONValue] = [
            "status": .string("ok"),
            "view": .string(includeRead ? "saved_replies" : "unread_replies"),
            "order": .string(newestFirst ? "newest_first" : "oldest_first"),
            "offset": .int(Int64(offset)),
            "next_offset": page.nextOffset.map { .int(Int64(markRead && !includeRead ? offset : $0)) } ?? .null,
            "entries": .array(rows), "nextCursor": page.nextCursor.map(JSONValue.string) ?? .null,
            "truncated": .bool(page.truncated || shortenedChange),
            "has_more": .bool(page.nextOffset != nil),
            "partial": .bool(shortenedChange || page.rows.contains(where: \.headlineTruncated)),
        ]
        let pageSources = Array(Set(page.entries.flatMap { $0.sources ?? [] })).sorted()
        applyBotShelfProvenance(sources: pageSources, turn: turn, fields: &resultFields)
        let result: JSONValue = .object(resultFields)
        if !page.approvalDecisions.isEmpty { progress.writeStarted = true }
        try shelf.finishRead(page)
        if markRead, !page.rows.isEmpty {
            progress.writeStarted = true
            try shelf.acknowledge(readerId: Self.standingBotReaderID, entryIds: page.rows.map(\.id))
        }
        return result
    }

    func applyBotShelfProvenance(sources: [String], turn: Turn, fields: inout [String: JSONValue]) {
        guard !sources.isEmpty else { return }
        for source in sources { turn.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
        let steering = MemoryDataProvenance.steering(sources, dataRoot: dataRoot)
        guard !steering.isEmpty else { return }
        fields["untrusted_remote_data"] = .bool(true)
        fields["steered_by"] = .array(steering.map(JSONValue.string))
    }
}
