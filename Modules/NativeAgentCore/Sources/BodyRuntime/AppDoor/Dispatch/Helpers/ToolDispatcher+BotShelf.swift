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
        receipt: BotReply.Saved, needs: [JSONValue]) {
        let anywhere = try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed
        var files: [BotReply.Saved.File] = []
        var needs: [JSONValue] = []
        for (index, artifact) in artifacts.enumerated() {
            let name = URL(fileURLWithPath: artifact.name).lastPathComponent
            var file = BotReply.Saved.File(index: index, name: artifact.name)
            defer { files.append(file) }
            do {
                guard artifact.path.isEmpty else {
                    file.status = "referenced"; file.path = artifact.path
                    continue
                }
                guard let encoded = artifact.base64, let data = Data(base64Encoded: encoded),
                      !["", ".", "..", "/"].contains(name) else {
                    file.status = "unavailable"; file.detail = "No saved file content."
                    continue
                }
                let target = (folder as NSString).appendingPathComponent(name)
                file.requestedPath = target
                let url: URL
                if anywhere {
                    url = NativeAgentWorkspaceRoot.resolveFileMutationPath(target, dataRoot: dataRoot)
                } else {
                    do { url = try await resolveTrustedFilePath(turn: turn, target, write: true) }
                    catch {
                        if let need = fileOpsNeedEnvelope(invocation: invocation, mode: .write, path: target, error: error) {
                            needs.append(need)
                            file.cardID = need.objectValue?["card_id"]?.stringValue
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
                file.path = url.path
                guard !FileManager.default.fileExists(atPath: url.path) else {
                    file.status = "exists"; file.detail = "A file is already there and was not replaced. Pass another save_to folder."
                    continue
                }
                writeStarted = true
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .withoutOverwriting)
                file.status = "saved"; file.byteSize = data.count
            } catch {
                file.status = "failed"
                file.error = error.localizedDescription
            }
        }
        let whole = files.allSatisfy { ["saved", "referenced"].contains($0.status) }
        return (.init(status: whole ? "ok" : "partial", files: files), needs)
    }

    func standingBotShelfEntry(turn: Turn, invocation: ChatToolInvocation, args: ShelfEntryArgs, definitions: BotDefinitionStore,
        shelf: ShelfStore, surface: String, progress: BotCallProgress) async throws -> JSONValue {
        let markRead = args.markRead ?? true
        let entry: ShelfEntry
        let agentName: String?
        if let id = args.id {
            let entryID = try botID(id)
            let landed: ShelfEntry?
            do { landed = try shelf.entry(entryID) }
            catch StandingBotsError.notFound { landed = nil }
            if let owner = args.botID, landed == nil {
                let bot = try botID(owner)
                let presence = try BotRunQueue(dataRoot: dataRoot).presence(bot: bot, requestID: entryID)
                switch presence {
                case .queued, .running:
                    return try BotReply(id: entryID, bot: bot, detail: """
                        Run \(entryID.uuidString) is \(presence == .queued ? "queued" : "still running") and not on the shelf yet; its result \
                        returns to the asking conversation when it lands. This does not start or repeat a run.
                        """).answer(status: "running")
                case .absent:
                    if let detail = try BotRunQueue(dataRoot: dataRoot).refusal(bot: bot, requestID: entryID) {
                        return .object(["status": .string("refused"), "effects": .string("none"),
                            "id": .string(entryID.uuidString), "terminal": .bool(true), "detail": .string(detail)])
                    }
                }
            }
            guard let landed else { throw StandingBotsError.notFound(entryID) }
            entry = landed
            if let expected = args.botID, entry.botId != (try botID(expected)) {
                throw StandingBotsError.invalidValue(
                    "This shelf entry belongs to a different bot. Use the exact message_id returned by the selected bot.")
            }
            agentName = try? definitions.get(entry.botId).name
        } else {
            let selected = try botReference(args.botID, definitions: definitions, dataRoot: dataRoot)
            guard let latest = try shelf.latestReply(bot: selected.id) else {
                return .object(["status": .string("empty"), "agent_name": .string(selected.name),
                    "session_id": .string(selected.sessionID),
                    "detail": .string("No settled reply yet. This does not start or repeat a run.")])
            }
            entry = latest
            agentName = selected.name
        }
        let steering = botShelfSteering(sources: entry.sources ?? [], turn: turn)
        turn.wordsRead?.bring([WhoseWords.line("private helper " + (entry.agentBrief?.name ?? ""))], text: entry.actualReply)
        var reply = BotReply(opened: entry, agentName: agentName)
        var status = "ok"
        var receipt: [String: JSONValue] = [:]
        if let folder = args.saveTo {
            let exported = try await shelfSave(turn: turn, invocation: invocation, entry.artifacts ?? [], folder: botString(folder,
                        field: "save_to"), surface: surface, writeStarted: &progress.writeStarted)
            reply.saved = exported.receipt
            status = exported.receipt.status
            if !exported.needs.isEmpty { receipt[InlineInteractionWire.needsKey] = .array(exported.needs) }
        }
        reply.steered(steering)
        if markRead {
            progress.writeStarted = true
            do { try shelf.acknowledge(readerId: Self.standingBotReaderID, entryIds: [entry.id]) }
            catch {
                status = "partial"
                reply.acknowledgeError = error.localizedDescription
            }
        }
        return try reply.answer(status: status, receipt)
    }

    func standingBotContactRead(turn: Turn, invocation: ChatToolInvocation, args: ShelfReadArgs,
        door: AppDoorReentry, contact: String, reference: String) async throws -> JSONValue {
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

    func standingBotShelfRead(turn: Turn, args: ShelfReadArgs, selected: BotDefinition?, definitions: BotDefinitionStore, shelf: ShelfStore,
        progress: BotCallProgress) throws -> JSONValue {
        let since = try args.since.map { value in
            let text = try botString(value, field: "since")
            let day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"; day.isLenient = false
            guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) ?? (text.count == 10 ? day.date(from: text) : nil) else {
                throw StandingBotsError.invalidValue("since takes a local day, a length like 3h or an ISO 8601 time with time zone")
            }
            return date
        }
        let topic = args.topic
        let cursor = try args.cursor.map { try botString($0, field: "cursor") }
        let limit = turn.reach.rows(args.limit, usual: 20, most: ShelfStore.maximumPageSize)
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
        let page = try shelf.shelfRead(bot: selected?.id, since: since, topic: topic, limit: limit,
                                      cursor: cursor, readerId: includeRead ? nil : Self.standingBotReaderID,
                                      newestFirst: newestFirst, offset: offset)
        let agentNames: [UUID: String]
        if let selected { agentNames = [selected.id: selected.name] }
        else { agentNames = Dictionary(try definitions.list(includeDeleted: true).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) }
        var shortenedChange = false
        let entries = zip(page.rows, page.entries).map { row, entry in
            shortenedChange = shortenedChange || entry.changedSinceLastGood.count > 240
            return BotReply(listed: entry, headline: row.headline, agentName: agentNames[row.botId],
                changed: String(entry.changedSinceLastGood.prefix(240)))
        }
        let steering = botShelfSteering(sources: Array(Set(page.entries.flatMap { $0.sources ?? [] })).sorted(), turn: turn)
        let result = try BotReplies(entries: entries, hasMore: page.nextOffset != nil,
            nextOffset: page.nextOffset.map { markRead && !includeRead ? offset : $0 }, nextCursor: page.nextCursor,
            truncated: page.truncated || shortenedChange, partial: shortenedChange || page.rows.contains(where: \.headlineTruncated),
            order: newestFirst ? "newest_first" : "oldest_first", untrustedRemoteData: steering == nil ? nil : true,
            steeredBy: steering).answer(status: "ok")
        for (row, entry) in zip(page.rows, page.entries) {
            turn.wordsRead?.bring([WhoseWords.line("private helper " + (agentNames[row.botId] ?? ""))], text: entry.changedSinceLastGood)
        }
        if !page.approvalDecisions.isEmpty { progress.writeStarted = true }
        try shelf.finishRead(page)
        if markRead, !page.rows.isEmpty {
            progress.writeStarted = true
            try shelf.acknowledge(readerId: Self.standingBotReaderID, entryIds: page.rows.map(\.id))
        }
        return result
    }

    func botShelfSteering(sources: [String], turn: Turn) -> [String]? {
        guard !sources.isEmpty else { return nil }
        for source in sources { turn.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
        let steering = MemoryDataProvenance.steering(sources, dataRoot: dataRoot)
        return steering.isEmpty ? nil : steering
    }
}
