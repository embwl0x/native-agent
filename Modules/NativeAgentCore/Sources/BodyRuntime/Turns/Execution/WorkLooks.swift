import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `WorkLooks.swift` | `WorkLooks`: the last reads of a piece of work, checked before its thought or alongside the user’s opening. A picture compares file versions and offers the original look. Other reads give scoped observations and changes |

actor WorkLooks {
    static let origin = "look"
    static let most = 6
    private static let room = 1_600
    private static let pictureCheck = "mind.picture_check"

    struct Look: Sendable {
        let action: String
        let args: [String: JSONValue]
        let before: (value: JSONValue, coverage: String)?
        var picture: Picture?
        var ask: SessionStory.Ask?
        var reach = Reach.mind
        var input: [String: JSONValue] { ["action": .string(action), "args": .object(args)] }
        var words: String {
            var shown = args
            if SessionStory.follows(action, args) { shown["since"] = nil }
            guard !shown.isEmpty, let text = try? JSONValue.object(shown).serialize(pretty: false) else { return action }
            return action + " " + text
        }
    }

    struct Picture: Sendable {
        let by: String
        let path: String
        let version: JSONValue?
        let earlier: DeskThing?

        init?(_ args: [String: JSONValue], receipt: [String: JSONValue], value: JSONValue?, account: [String: JSONValue]) {
            guard let by = receipt["id"]?.nonblankString, let path = ThingArgument.id(args["path"]), !path.isEmpty,
                  !path.hasPrefix(FileSystemActions.Original.prefix),
                  args["sheet"] != .bool(true), args["paths"]?.arrayValue == nil, args["match"]?.stringValue == nil, args["raw"] != .bool(true) else { return nil }
            let fields = value?.objectValue
            let version = receipt["pictureVersion"]
            guard version != nil || fields?["image_pixels"] == .bool(true) || fields?["read_mode"] == .string("ocr")
                || args["crop"]?.arrayValue != nil || args["at"]?.doubleValue != nil
                || VerifiedImageRead.imageMIME(forExtension: (path as NSString).pathExtension) != nil
                    && args["query"]?.trimmedString == nil && args["tail"] != .bool(true) else { return nil }
            self.by = by
            self.path = path
            self.version = version
            earlier = version == nil ? MemoryManagerAct.witnessed(in: account).compactMap { DeskThing($0) }.first : nil
        }

        static func change(at url: URL, version: JSONValue?, earlier: DeskThing? = nil, turn: Turn) throws -> String? {
            if let off = try MacDocumentRead.disabled(MacDocumentRead.fileKind(url.path), root: turn.dataRoot) {
                throw ToolFailureError(off.words, effects: .none, code: off.code)
            }
            if let version {
                guard let saved = version.stringValue, saved.utf8.count == 64, saved.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return "Revision unknown." }
                guard let now = try FileSystemActions.currentVersion(url) else { return "File absent." }
                return saved == now ? nil : "File modified."
            }
            guard let earlier, earlier.name == url.path, !earlier.absent, let stamp = earlier.revision else { return "Revision unknown." }
            guard let current = DeskThing.file(url)?.revision else {
                return try DeskThing.missing(url.path) == nil ? "Revision unknown." : "File absent."
            }
            return stamp == current ? nil : "File modified."
        }

        func check(surface: String, turn: Turn) async -> Found {
            guard Presences.shown(to: turn), !Task.isCancelled else { return .unread("File access unavailable") }
            do {
                let files = ToolDispatcher(dataRoot: turn.dataRoot)
                let full = try await files.fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed
                let url = try await WorkLooks.file(path, files: files, full: full, turn: turn)
                return .picture(try Self.change(at: url, version: version, earlier: earlier, turn: turn))
            } catch { return .unread("I couldn’t check the file revision.") }
        }
    }

    static func file(_ path: String, files: ToolDispatcher, full: Bool, turn: Turn) async throws -> URL {
        let url = if full && !turn.fileAccessCeiling.workspace && path != "docs" && !path.hasPrefix("docs/") {
            path.hasPrefix("/") ? NativeAgentWorkspaceRoot.canonicalFileURL(URL(fileURLWithPath: path))
                : NativeAgentWorkspaceRoot.resolveFileMutationPath(path, dataRoot: turn.dataRoot)
        } else { try await files.resolveTrustedFilePath(turn: turn, path) }
        try files.requireNonSensitiveReadPath(turn: turn, url, tool: "read_file")
        return url
    }

    static func source(_ payload: [String: JSONValue]) -> String? {
        guard let receipt = payload["receipt"]?.objectValue, let action = receipt["action"]?.stringValue,
              var args = payload[TurnTraceEvent.calledKey]?.objectValue else { return nil }
        if SessionStory.follows(action, args) {
            args["since"] = nil
            args["limit"] = nil
        }
        return try? JSONValue.array([.string(action), .object(args), .bool(receipt["reader"] == .string("code"))]).serializedSHA256()
    }

    private struct Coming: Sendable {
        var at: Date?
        var turn: String?
        var covered = true
        var looks: [Look] = []
        var done: [String] = []
    }

    enum Found: Sendable {
        case read(String?, coverage: String, news: String?, compared: Bool, at: Date)
        case unread(String)
        case picture(String?)

        static func fresh(_ look: Look, change: String) -> String {
            change + " Pixels haven’t been compared. For a fresh look, use " + look.words
        }

        func line(_ look: Look, turn: Turn, surface: String, changesOnly: Bool = false) -> String? {
            switch self {
            case .picture(let change):
                guard let change else { return nil }
                return Self.fresh(look, change: change)
            case .unread(let reason): return String(look.words.prefix(look.action.count + 201)) + " unread: " + TurnTraceRedactor.redactText(reason)
            case let .read(name, coverage, news, compared, at):
                if changesOnly, news == nil, coverage == "complete" { return nil }
                let held = name.flatMap { ScriptObservations.Lookup(surface: surface).read($0, turn: turn) }
                if name != nil, held == nil { return look.action + " observation unavailable" }
                let label = held.map { "reads['\($0.name)']" } ?? "unheld"
                let scope = coverage == "complete" ? "" : " " + coverage
                let stamp = NamedThing.moment(at, at: Date())
                let head = look.action + " " + label + scope + " " + stamp
                let args = look.words.dropFirst(look.action.count)
                let available = 199 - label.count - scope.count - stamp.count
                let shown = args.count > available ? String(args.prefix(max(0, available - 1))) + "…" : String(args)
                guard let news, !changesOnly else { return head + shown + (!changesOnly ? " still" : news == nil ? "" : compared ? " changed" : " · can’t be compared with the earlier read") }
                return head + shown + "\n" + (news.count > WorkLooks.room ? String(news.prefix(WorkLooks.room - 1)) + "…" : news)
            }
        }
    }

    let holdsOpening: Bool
    private var words: String?
    private var unchanged = false
    private let looking = Mutex<Task<Void, Never>?>(nil)

    init(holdsOpening: Bool) { self.holdsOpening = holdsOpening }

    static func open(surface: String, session: String?, tools: any ToolDispatchClient, turn: Turn, work: ChatTurnWork) async -> WorkLooks? {
        guard turn.doorPreview == nil, turn.partID == nil, !turn.untrustedSteering, !turn.looksFresh else { return nil }
        let wake = turn[WorkConversation.Wake.self]
        guard let session, wake != nil || TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: turn.dataRoot, turn: turn) else { return nil }
        let looks = WorkLooks(holdsOpening: wake != nil)
        await looks.begin(wake?.item, surface: surface, session: session, tools: tools, turn: turn, work: work)
        return looks
    }

    private func begin(_ woken: DeskItem?, surface: String, session: String, tools: any ToolDispatchClient, turn: Turn, work: ChatTurnWork) {
        let task = Task {
            var item = woken
            if item == nil { item = await Self.about(turn.userText ?? "", session: session, turn: turn) }
            guard let item, Self.trusted(item, dataRoot: turn.dataRoot) else { return }
            let read = await Self.look(at: item, surface: surface, tools: tools, turn: turn, work: work)
            words = read?.words
            unchanged = read?.unchanged == true
        }
        looking.withLock { $0 = task }
    }

    nonisolated func stop() { looking.withLock { $0?.cancel() } }

    func stillWaiting() async -> Bool {
        guard holdsOpening, let task = looking.withLock({ $0 }) else { return false }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return unchanged
    }

    func ready() async -> String? {
        if holdsOpening, let task = looking.withLock({ $0 }) {
            await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }
        defer { words = nil }
        return words
    }

    private static func trusted(_ item: DeskItem, dataRoot: URL) -> Bool {
        guard let step = item.step else { return false }
        return PeerTrust.ownerTrustsAll(step.peers + step.elevated, dataRoot: dataRoot)
    }

    private static func about(_ message: String, session: String, turn: Turn) async -> DeskItem? {
        let root = turn.dataRoot
        guard let items = try? await DeskStore(dataRoot: root).liveState().items.filter({ !$0.status.isTerminal && $0.step != nil }) else { return nil }
        if let handle = WorkConversation.handle(session) { return items.first { $0.handle == handle } }
        let open = WorkConversation.opened(items.map(\.handle), dataRoot: root), pieces = items.filter { open[$0.handle] != nil }
        let spoken = Set(message.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        if let ref = turn.rows.inHand?.madePiece?.reference {
            let item = (try? MakeStudio(dataRoot: root).readMeta(ref))?.reason?.item
            if let its = pieces.first(where: { piece in
                if case .made(ref, _)? = piece.step?.best { return true }
                return piece.handle == item || piece.round?.owed.contains { DeskThing.madeRef($0) == ref } == true
            }) { return its }
        }
        let held = [turn.rows.inHand?.start?.block, turn.rows.inHand?.page].compactMap { $0 }
        if let named = pieces.first(where: { piece in
            spoken.contains("desk." + piece.alias.lowercased()) || held.contains { $0.contains(piece.handle) }
        }) { return named }
        guard !pieces.isEmpty, let titles = try? WorkContextQuery.topics(pieces.map(\.plainTitle), dataRoot: root) else { return nil }
        let titled = zip(pieces, titles).filter { $1.score(message) >= WorkContextQuery.named }
        return titled.count == 1 ? titled[0].0 : nil
    }

    @concurrent private static func look(at item: DeskItem, surface: String, tools: any ToolDispatchClient, turn: Turn, work: ChatTurnWork) async -> (words: String, unchanged: Bool)? {
        do {
            let session = WorkConversation.id(item.handle)
            let coming = try await last(on: session, before: turn)
            guard !coming.looks.isEmpty || !coming.done.isEmpty else { return nil }
            var bounded = turn
            if let ceiling = item.step?.fileAccessCeiling { bounded.fileAccessCeiling = turn.fileAccessCeiling.intersecting(ceiling) }
            let limited = bounded
            let found = await withTaskGroup(of: (Int, Found).self) { group in
                for (index, look) in coming.looks.enumerated() {
                    group.addTask { (index, await repeated(look, surface: surface, tools: tools, turn: limited, work: work)) }
                }
                var found: [Int: Found] = [:]
                for await (index, answer) in group { found[index] = answer }
                return found
            }
            guard !Task.isCancelled else { return nil }
            let pictures = coming.looks.compactMap { $0.picture?.by }
            if !pictures.isEmpty, (turn.verifiedSessionID ?? turn.session) == session {
                TurnTraceBus.fireFromContext(kind: pictureCheck, sessionId: session, surface: surface,
                    payload: .object(["phase": .string("end"), "by": .array(pictures.map(JSONValue.string))]), turn: turn)
            }
            let unchanged = coming.covered && coming.turn != nil && coming.turn == item.round?.quietTurn
                && coming.done.isEmpty && !coming.looks.isEmpty && found.count == coming.looks.count
                && found.values.allSatisfy {
                    if case .picture(nil) = $0 { return true }
                    if case .read(_, coverage: "complete", news: nil, compared: _, at: _) = $0 { return true }
                    return false
                }
            return (told(item, coming: coming, found: found, turn: turn, surface: surface), unchanged)
        } catch {
            return Task.isCancelled ? nil : ("[I couldn’t read the saved calls for desk.\(item.alias).]", false)
        }
    }

    private static func told(_ item: DeskItem, coming: Coming, found: [Int: Found], turn: Turn, surface: String) -> String {
        let reads = coming.looks.enumerated().compactMap { index, look in
            found[index]?.line(look, turn: turn, surface: surface)
        }
        let when = coming.at.map { MyQueue.shown($0) } ?? "last time"
        var lines = ["[I was on desk.\(item.alias) \(when)."]
        if !reads.isEmpty { lines.append("Evidence now:\n" + EvidenceFrame.quoted(reads.joined(separator: "\n"))) }
        if item.aim == nil, !coming.done.isEmpty { lines.append("Done then: " + coming.done.joined(separator: ", ") + ".") }
        return lines.joined(separator: "\n") + "]"
    }

    private static func last(on session: String, before turn: Turn) async throws -> Coming {
        var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch", pictureCheck], limit: 160, newestFirst: true)
        query.conversation = session
        query.holding = ["$.payload.phase": try JSONValue.string("end").serialize(pretty: false)]
        var coming = Coming(), own: [Look] = [], bodys: [Look] = []
        var seen: Set<String> = []
        let store = ExperienceStore.at(turn.dataRoot)
        let details = try await store.details(query)
        let prior = details.drop(while: { $0.subject == turn.id })
        guard let head = prior.first else { return coming }
        coming.turn = head.subject
        coming.at = head.at
        let last = prior.prefix { $0.subject == head.subject }
        var calls = last.filter { $0.kind == "tool.dispatch" }
        if let check = last.first(where: { $0.kind == pictureCheck }) {
            let ids = try? JSONValue.parse(check.row).objectValue?["payload"]?.objectValue?["by"]?.arrayValue
            let held = Set(ids?.compactMap(\.nonblankString) ?? [])
            if held.isEmpty || held.count != ids?.count || held.count > most { coming.covered = false }
            else {
                var kept = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"], newestFirst: true)
                kept.conversation = session
                kept.closingDispatchIDs = held
                let pictures = try await store.details(kept)
                if pictures.count != held.count { coming.covered = false }
                calls.append(contentsOf: pictures)
            }
        }
        for detail in calls {
            guard let row = try? JSONValue.parse(detail.row).objectValue, let payload = row["payload"]?.objectValue,
                  let receipt = payload["receipt"]?.objectValue, let action = receipt["action"]?.stringValue else { coming.covered = false; continue }
            let carried = detail.subject != head.subject
            if carried && action != "files.read" { coming.covered = false; continue }
            let effects = receipt["resultReceipt"]?.objectValue?["effects"]
            if effects == .string("occurred") || effects == .string("unknown") || effects == .string("partial") {
                let line = effects == .string("occurred") ? action : action + " (whether it landed is not known; check before doing it again)"
                if !coming.done.contains(line) { coming.done.append(line) }
                continue
            }
            let automatic = payload["automaticOrigin"] == .string(origin)
            let looked = carried || automatic
            let ask = SessionStory.Ask.saved(row["actAccount"]?.objectValue?["ask"])
            guard let key = ask?.address ?? source(payload) else { coming.covered = false; continue }
            guard seen.insert(key).inserted else { continue }
            guard looked ? bodys.count < most : own.count < most,
                  let look = try await Self.look(from: payload, account: row["actAccount"]?.objectValue ?? [:], ask: ask, turn: turn) else { coming.covered = false; continue }
            if carried && look.picture == nil { coming.covered = false; continue }
            let complete = look.picture?.version != nil
                ? row["actAccount"]?.objectValue?["outcome"]?.objectValue?["coverage"] == .string("complete")
                : look.before?.coverage == "complete"
            if !complete || automatic && look.picture != nil { coming.covered = false }
            if looked { bodys.append(look) } else { own.append(look) }
        }
        if own.count + bodys.count > most || details.count == 160 && details.last?.subject == coming.turn { coming.covered = false }
        coming.looks = Array((own + bodys).prefix(most))
        coming.done = Array(coming.done.prefix(8))
        return coming
    }

    static func look(from payload: [String: JSONValue], account: [String: JSONValue], ask: SessionStory.Ask?, turn: Turn) async throws -> Look? {
        guard payload["status"] == .string("ok"), let receipt = payload["receipt"]?.objectValue, let action = receipt["action"]?.stringValue,
              let args = payload[TurnTraceEvent.calledKey]?.objectValue, !action.hasPrefix("trace."), !action.hasPrefix("result."),
              action != "make.read" || args["evidence"] == nil, args["speed_test"] != .bool(true) else { return nil }
        if let effects = receipt["resultReceipt"]?.objectValue?["effects"]?.stringValue, effects != "none" { return nil }
        if action == "files.read", receipt["id"]?.nonblankString == nil { return nil }
        let versioned = action == "files.read" && receipt["pictureVersion"] != nil
        let saved: JSONValue? = versioned ? nil : await answer(in: payload, turn: turn)
        let before = saved.map { receipt in
            let value = ToolResult.stepAnswer(receipt)
            return (value: value, coverage: ScriptObservations.coverage(receipt, value: value))
        }
        var next = args
        if let ask {
            guard SessionStory.follows(action, args), (action == "claude.read") == (ask.offset != nil) else { return nil }
            let key = action == "claude.read" ? "session" : "thread"
            guard let named = args[key]?.nonblankString, ask.session.hasPrefix(named.lowercased()) else { return nil }
            next[key] = .string(ask.session)
            next["since"] = .string(ask.through)
            if action == "codex.read" { next["agent"] = .string(ask.agent) }
        } else if SessionStory.follows(action, args), let result = before?.value.objectValue,
           let through = result["through"]?.nonblankString {
            let key = action == "claude.read" ? "session" : "thread"
            next[key] = result[key] ?? args[key]
            next["since"] = .string(through)
        }
        let picture = action == "files.read" ? Picture(next, receipt: receipt, value: before?.value, account: account) : nil
        if versioned && picture == nil { return nil }
        let call = ActionCall(action: action, args: next)
        guard let followed = AgentJobs.automaticRead(call, prior: before?.value, scope: turn.verifiedSessionID, root: turn.dataRoot) else { return nil }
        let look = Look(action: followed.action, args: followed.args, before: followed.action == action ? before : nil, picture: picture, ask: ask,
                        reach: receipt["reader"] == .string("code") ? .code(room: Reach.script) : .mind)
        guard try await AppToolExecutor.doorStoreRead({ try AppToolExecutor.doorReadOnly(look.input, turn: turn) != nil }) else { return nil }
        return look
    }

    private static func answer(in payload: [String: JSONValue], turn: Turn) async -> JSONValue? {
        if let handle = payload["result_recovery"]?.objectValue?["result_handle"]?.stringValue {
            return await ProviderToolResultRecoveryStore.shared.whole(handle, dataRoot: turn.dataRoot, turn: turn)
        }
        return payload["result"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) }
    }

    private static func recorded(_ answer: JSONValue, of look: Look, turn: Turn) -> JSONValue? {
        let ran = ToolNameAliases.ranTool("app", input: look.input)
        let safe = TurnTraceRedactor.redactValue(MacInjectionResultRedaction.redacted(tool: ran,
            result: MacScreenViewResultRedaction.redacted(tool: ran, result: answer), turn: turn))
        guard let text = try? safe.serialize(pretty: false) else { return nil }
        return try? JSONValue.parse(Data(ChatSecretRedactor.redactText(text).utf8))
    }

    static func repeated(_ look: Look, surface: String, tools: any ToolDispatchClient, turn: Turn, work: ChatTurnWork) async -> Found {
        if let picture = look.picture { return await picture.check(surface: surface, turn: turn) }
        var scoped = turn.with(\.invocationID, UUID().uuidString).with(\.reach, look.reach)
        scoped[SessionStory.Ask.self] = look.ask
        let call = scoped
        let observe = ScriptObservations.current(call)?.begin(turn: call, surface: surface)
        let answer: JSONValue
        do {
            answer = try await TurnTraceContext.$automaticOrigin.withValue(origin) {
                try await AppDoorReentry.call("app", input: look.input, surface: surface,
                    turn: call, invocation: work.invocation, tools: tools)
            }
        } catch { return .unread(String(error.localizedDescription.prefix(160))) }
        guard ChatToolOutcome.outputLooksSuccessful(answer) else {
            return .unread(String((ChatToolOutcome.failureDetail(answer) ?? "it did not answer").prefix(160)))
        }
        guard let kept = recorded(answer, of: look, turn: turn) else { return .unread("its answer could not be read") }
        let action = try? AppActions.action(look.action, dataRoot: turn.dataRoot, turn: turn)
        let value = ToolResult.stepAnswer(kept)
        let at = Date()
        let note = observe?(look.input, answer, value)
        let handle = note?["not_held"] == nil ? note?["result_handle"]?.stringValue : nil
        let coverage = note?["coverage"]?.stringValue ?? ScriptObservations.coverage(kept, value: value)
        let prior = look.before?.value
        if SessionStory.follows(look.action, look.args), look.args["since"] != nil, let fields = value.objectValue {
            let update = SessionStory.news(fields, previous: prior?.objectValue, following: look.ask)
                ?? (look.before?.coverage == "complete" ? nil : "Earlier reading incomplete.")
            return .read(handle, coverage: coverage, news: update, compared: look.before?.coverage == "complete", at: at)
        }
        let rolling = WorkRows.rollingLists(in: value, for: look.input)
        func primary(_ value: JSONValue) -> String? {
            guard rolling.isEmpty, let fields = value.objectValue, let action else { return nil }
            return AppScriptRunner.Host.coveredKey(fields, action: action)
        }
        let key = primary(value)
        let matching: Bool
        if let prior {
            matching = look.before?.coverage == coverage && primary(prior) == key && WorkRows.window(prior) == WorkRows.window(value)
        } else { matching = false }
        var looked = action?.looked ?? []
        if !rolling.isEmpty { looked.insert("since") }
        let news = WorkRows.news(in: value, since: prior, primary: key, looked: looked,
                                 matching: matching, partial: coverage != "complete", pages: coverage == "complete" ? rolling : nil, action: look.action)
        return .read(handle, coverage: coverage, news: news, compared: matching, at: at)
    }
}
