import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `WorkLooks.swift` | `WorkLooks`: the reads a piece of work's last coming made, repeated by the body before its thought opens or beside the user's opening, held as scoped script observations with what is new in each and what that coming had already done; the work is found by what the user names or holds, a piece in Make it chose, owes or made among them |

actor WorkLooks {
    static let origin = "look"
    static let most = 6
    private static let room = 1_600

    struct Look: Sendable {
        let action: String
        let args: [String: JSONValue]
        let before: JSONValue?
        var reach = Reach.mind
        var input: [String: JSONValue] { ["action": .string(action), "args": .object(args)] }
        var words: String {
            var shown = args
            if SessionStory.follows(action, args) { shown["since"] = nil }
            guard !shown.isEmpty, let text = try? JSONValue.object(shown).serialize(pretty: false) else { return action }
            return action + " " + text
        }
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
        var looks: [Look] = []
        var done: [String] = []
    }

    enum Found: Sendable {
        case read(String?, coverage: String, news: String?, at: Date)
        case unread(String)

        func line(_ look: Look, turn: Turn, surface: String, changesOnly: Bool = false) -> String? {
            switch self {
            case .unread(let reason): return String(look.words.prefix(look.action.count + 201)) + " unread: " + TurnTraceRedactor.redactText(reason)
            case let .read(name, coverage, news, at):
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
                guard let news else { return head + shown + (changesOnly ? "" : " still") }
                return head + shown + "\n" + (news.count > WorkLooks.room ? String(news.prefix(WorkLooks.room - 1)) + "…" : news)
            }
        }
    }

    let holdsOpening: Bool
    private var words: String?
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
            words = await Self.look(at: item, surface: surface, tools: tools, turn: turn, work: work)
        }
        looking.withLock { $0 = task }
    }

    nonisolated func stop() { looking.withLock { $0?.cancel() } }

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

    @concurrent private static func look(at item: DeskItem, surface: String, tools: any ToolDispatchClient, turn: Turn, work: ChatTurnWork) async -> String? {
        do {
            let coming = try await last(on: WorkConversation.id(item.handle), before: turn)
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
            return told(item, coming: coming, found: found, turn: turn, surface: surface)
        } catch {
            return Task.isCancelled ? nil : "[I couldn’t read the saved calls for desk.\(item.alias).]"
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
        var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"], limit: 160, newestFirst: true)
        query.conversation = session
        query.holding = ["$.payload.phase": try JSONValue.string("end").serialize(pretty: false)]
        var coming = Coming(), id: String?, own: [Look] = [], bodys: [Look] = []
        var seen: Set<String> = []
        for detail in try await ExperienceStore.at(turn.dataRoot).details(query) where detail.subject != turn.id {
            if let id, id != detail.subject { break }
            guard let payload = try JSONValue.parse(detail.row).objectValue?["payload"]?.objectValue,
                  let receipt = payload["receipt"]?.objectValue, let action = receipt["action"]?.stringValue else { continue }
            id = detail.subject
            coming.at = coming.at ?? detail.at
            let effects = receipt["resultReceipt"]?.objectValue?["effects"]
            if effects == .string("occurred") || effects == .string("unknown") || effects == .string("partial") {
                let line = effects == .string("occurred") ? action : action + " (whether it landed is not known; check before doing it again)"
                if !coming.done.contains(line) { coming.done.append(line) }
                continue
            }
            let looked = payload["automaticOrigin"] == .string(origin)
            guard looked ? bodys.count < most : own.count < most,
                  let key = source(payload), seen.insert(key).inserted else { continue }
            guard let look = try await Self.look(from: payload, turn: turn) else { continue }
            if looked { bodys.append(look) } else { own.append(look) }
        }
        coming.looks = Array((own + bodys).prefix(most))
        coming.done = Array(coming.done.prefix(8))
        return coming
    }

    static func look(from payload: [String: JSONValue], turn: Turn) async throws -> Look? {
        guard payload["status"] == .string("ok"), let receipt = payload["receipt"]?.objectValue, let action = receipt["action"]?.stringValue,
              let args = payload[TurnTraceEvent.calledKey]?.objectValue, !action.hasPrefix("trace."), !action.hasPrefix("result."),
              action != "make.read" || args["evidence"] == nil else { return nil }
        if let effects = receipt["resultReceipt"]?.objectValue?["effects"]?.stringValue, effects != "none" { return nil }
        let before = await answer(in: payload, turn: turn)
        var next = args
        if SessionStory.follows(action, args), let result = before.map(ToolResult.stepAnswer)?.objectValue,
           let through = result["through"]?.nonblankString {
            let key = action == "claude.read" ? "session" : "thread"
            next[key] = result[key] ?? args[key]
            next["since"] = .string(through)
        }
        let look = Look(action: action, args: next, before: before,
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
        let call = turn.with(\.invocationID, UUID().uuidString).with(\.reach, look.reach)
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
        let prior = look.before.map(ToolResult.stepAnswer)
        if SessionStory.follows(look.action, look.args), look.args["since"] != nil, let fields = value.objectValue {
            let update = SessionStory.news(fields, previous: prior?.objectValue)
            return .read(handle, coverage: coverage, news: update, at: at)
        }
        let rolling = WorkRows.rollingLists(in: value, for: look.input)
        func primary(_ value: JSONValue) -> String? {
            guard rolling.isEmpty, let fields = value.objectValue, let action else { return nil }
            return AppScriptRunner.Host.coveredKey(fields, action: action)
        }
        func page(_ value: JSONValue) -> [String: JSONValue]? {
            value.objectValue?.filter { key, _ in
                ["page", "offset", "start", "skip", "limit", "row_cap"].contains(key)
                    || key.hasSuffix("_offset") && !key.hasPrefix("next_")
            }
        }
        let key = primary(value)
        let matching: Bool
        if let before = look.before, let prior {
            matching = ScriptObservations.coverage(before, value: prior) == coverage && primary(prior) == key && page(prior) == page(value)
        } else { matching = false }
        var looked = action?.looked ?? []
        if !rolling.isEmpty { looked.insert("since") }
        let news = WorkRows.news(in: value, since: prior, primary: key, looked: looked,
                                 matching: matching, partial: coverage != "complete", pages: coverage == "complete" ? rolling : nil)
        return .read(handle, coverage: coverage, news: news, at: at)
    }
}
