import SenseCore
import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeAgentEngine+DeskFace.swift` | The Desk packet `native-desk` draws: its facts (a job with the day and the way it ended, whether anything is made), its rows' keys (no Reply where an approval owns the question), what waits on the user with its answers, Reminders levers, Veto key levers; names on saved handoffs checked against contacts. File links resolve against the current results and file access |

extension NativeAgentEngine {
    static let deskPart = "native-desk"

    @concurrent func deskPacket() async throws -> PartFaces.Packet {
        let snapshot = await desk.facePage()
        return try await deskPacket(opening: desk.faceItem, from: snapshot)
    }

    @concurrent private func deskPacket(opening item: String?, from snapshot: DeskPageSnapshot, detail: Bool = false) async throws -> PartFaces.Packet {
        let state = await MainActor.run {
            var scheduleCurrent = false
            if case .some(.current) = desk.timesFeedState { scheduleCurrent = true }
            return (selected: item, liveError: desk.liveUpdateError, scheduleError: desk.timesFeedState?.failureDetail,
                    scheduleRead: desk.timesFeedState != nil, scheduleCurrent: scheduleCurrent)
        }
        try Task.checkCancellation()
        guard let board = snapshot.board else {
            throw PartCallError(code: "desk_unavailable", message: "The Desk has not returned a board reading.")
        }
        let members = detail ? snapshot.items.filter { $0.handle == item || $0.parent == item } : snapshot.items
        let pieces = await DeskPieceShelf.read(make, items: members, dataRoot: dataRoot)
        var readingSources: [String: [String]] = detail ? [:] : board.waiting.face.readingSources
        var facts = deskFacts(snapshot, pieces: pieces, liveError: state.liveError, scheduleError: state.scheduleError,
                              scheduleRead: state.scheduleRead, scheduleCurrent: state.scheduleCurrent, detail: detail ? item : nil, readingSources: &readingSources)
        if !detail { facts["night"] = .object(await nextNightReading()) }
        let chosen = state.selected.flatMap { handle in
            snapshot.items.first { $0.handle == handle }.flatMap { TodaySource.chosenRow($0, dataRoot: dataRoot) }
        }
        facts["selected"] = deskSelectedFacts(snapshot, selected: state.selected, pieces: pieces, chosen: chosen?.title, readingSources: &readingSources)
        facts["keys"] = deskKeys(snapshot, selected: state.selected, chosen: chosen?.open, detail: detail)
        if facts.values.contains(where: { Self.namesPeer($0) }) {
            do {
                let names = try AgentPeerStore(dataRoot: dataRoot).list().reduce(into: [String: String]()) { $0["peer:" + $1.id] = $1.name }
                facts = facts.mapValues { Self.named($0, names) }
            } catch {
                var unavailable = facts["unavailable"]?.objectValue ?? [:]
                unavailable["contacts"] = .string("Contacts could not be read: " + error.localizedDescription)
                facts["unavailable"] = .object(unavailable)
            }
        }
        let selection = facts["selected"]?.objectValue
        let selectedItem = selection?["found"] == .bool(true) ? selection?["handle"]?.stringValue : nil
        facts["table"] = pieces.standingTable(snapshot.board?.deskState?.items, dataRoot: dataRoot, selectedItem: selectedItem, sliceOnly: detail)
        let levers = deskLevers(snapshot, selected: state.selected, detail: detail)
        return PartFaces.Packet(facts: .object(facts), epoch: board.revision, levers: levers.page, keyLevers: levers.keyed,
                                readingSources: readingSources)
    }

    @concurrent public func workFile(_ named: String) async throws -> URL {
        let handle = String(named.prefix { $0 != "/" })
        guard let item = try await desk.store.liveState().items.first(where: { $0.isPursuit && $0.handle == handle }),
              let path = item.results.map(\.words).first(where: { $0.hasPrefix("/") && item.fileResult($0) == named }) else {
            throw PartCallError(code: "output_unavailable", message: "I no longer have that file among the results.")
        }
        switch await SecurityCenter.fencedAttachment(path, dataRoot: dataRoot, turn: nil) {
        case .success(let file): return file
        case .failure(let refusal): throw PartCallError(code: refusal.reason, message: refusal.detail)
        }
    }

    @concurrent public func deskSelection(_ named: String) async throws -> String {
        let state = try await desk.store.liveState()
        let found: DeskItem?
        do { found = try state.matching(named).first }
        catch { throw WireFailure(code: "desk_item_ambiguous", message: error.localizedDescription, cause: nil, effects: .none) }
        guard let handle = found?.handle else {
            let message = PageFaceKey.madeRef(named).map { "\(named) is a piece in Make. make.read opens it with ref \($0); only a Desk item opens here." }
                ?? "No Desk item is named \(named). Name it as desk.read does: desk.<number>, its handle or its exact title."
            throw WireFailure(code: "desk_item_missing", message: message, cause: nil, effects: .none)
        }
        return handle
    }

    @concurrent public func deskCapture(opening named: String) async throws -> (selected: String?, face: PartFaceSnapshot) {
        let selected = named == "board" ? nil : try await deskSelection(named)
        let snapshot = await desk.refreshPage()
        try Task.checkCancellation()
        if let selected, !snapshot.items.contains(where: { $0.handle == selected }) {
            let message = snapshot.deskUnavailable ?? "The requested Desk item is absent from the current reading."
            throw WireFailure(code: "desk_item_unselected", message: message, cause: nil, effects: .none)
        }
        let packet = try await deskPacket(opening: selected, from: snapshot)
        let face = try await pages.project(page: "desk", packet: packet)
        if let failure = face.error { throw failure }
        return (selected, face)
    }

    @concurrent func deskItemHandle(_ named: String) async throws -> String? {
        if named.hasPrefix("execution:") {
            let id = String(named.dropFirst("execution:".count))
            return try AgentJobStore(dataRoot: dataRoot).jobs().contains { $0.id == id } ? named : nil
        }
        let state = try await DeskStore(dataRoot: dataRoot).liveState()
        return try state.matching(named).first?.handle
    }

    @concurrent func deskItemFace(_ named: String, detail: Bool) async throws -> (face: PartFace, sources: [String: [String]]) {
        guard let handle = try await deskItemHandle(named) else {
            throw PartCallError(code: "item_unavailable",
                message: "No Desk item is named \(named). Name it as the Desk does: desk.<number>, its handle or its exact title.")
        }
        let packet = try await deskPacket(opening: handle, from: desk.loadPage(), detail: detail)
        guard let file = try AbilityStore(dataRoot: dataRoot).read(id: Self.deskPart), file.record["status"] == .string("active"),
              let version = file.record["codeFingerprint"]?.stringValue else {
            throw PartCallError(code: "desk_part_unavailable", message: "The Desk's part has no active selected projection.")
        }
        switch await tools.face(id: Self.deskPart, input: packet.facts, version: version) {
        case .failure(let error): throw error
        case .success(let projected):
            let bound = try projected.bound(to: PartFace.Keys(packet: packet.facts), levers: packet.levers, keyLevers: packet.keyLevers)
            let drawn = PartFaceSnapshot(part: Self.deskPart, version: version, sourceEpoch: packet.epoch, status: .ready, face: bound,
                                         error: nil, owed: packet.owed, levers: packet.levers, keyLevers: packet.keyLevers).drawnFace
            guard let drawn else { throw PartCallError(code: "bad_face", message: "The Desk's opened item drew no face.") }
            return (drawn, packet.readingSources)
        }
    }

    static func namesPeer(_ value: JSONValue, shown: Bool = false) -> Bool {
        switch value {
        case .object(let fields): fields.contains { namesPeer($0.value, shown: $0.key == "title" || $0.key == "summary") }
        case .array(let items): items.contains { namesPeer($0) }
        case .string(let words): shown && words.contains("peer:")
        default: false
        }
    }

    static func named(_ value: JSONValue, _ names: [String: String], shown: Bool = false) -> JSONValue {
        switch value {
        case .object(let fields):
            return .object(Dictionary(uniqueKeysWithValues: fields.map { ($0.key, named($0.value, names, shown: $0.key == "title" || $0.key == "summary")) }))
        case .array(let items): return .array(items.map { named($0, names) })
        case .string(let words) where shown && words.contains("peer:"):
            return .string(names.reduce(words) { $0.replacingOccurrences(of: $1.key, with: $1.value) })
        default: return value
        }
    }

    private static func closeAction(_ item: DeskItem) -> PageKeyAction {
        .calls("close", role: .destructive, "desk.close", ["handle": .string(item.handle), "reason": .string(DeskQuickAction.deskCloseOutcome),
            "expected_updated_at": .string(item.updatedAt)])
    }

    static func deskItemActions(_ item: DeskItem) -> [PageKeyAction] {
        guard !item.status.isTerminal else { return [] }
        var actions: [PageKeyAction] = [
            .mac("reply", opens: DeskReply(handle: item.handle).link),
            closeAction(item),
            .mac("note", opens: DeskMacPlace.note(item.handle).link),
        ]
        if item.deferUntil != nil { actions.append(.calls("unpark", "desk.defer", ["handle": .string(item.handle), "until": .string("")])) }
        return actions
    }

    static func vetoable(_ item: DeskItem) -> Bool {
        !item.status.isTerminal && DeskBoardLayout.isPursuitLaneItem(item) && item.pursuit != nil
    }

    func deskLevers(_ snapshot: DeskPageSnapshot, selected: String?, detail: Bool = false) -> (page: [PartFace.Section], keyed: [PartFace.Section]) {
        func veto(_ item: DeskItem) -> PartFace.Action? {
            guard Self.vetoable(item) else { return nil }
            return .init(id: "veto", label: "Veto", role: .destructive, call: .init("desk.veto", ["handle": .string(item.handle)]))
        }
        var rows: [PartFace.Row] = detail ? [] : snapshot.boardItems.compactMap { item in
            veto(item).map { PartFace.Row(id: item.handle, title: item.title, actions: [$0]) }
        }
        if let handle = selected, let item = snapshot.boardItems.first(where: { $0.handle == handle }), let action = veto(item) {
            rows.append(.init(id: "item-action:veto", title: "Veto", actions: [action]))
        }
        let keyed: [PartFace.Section] = rows.isEmpty ? [] : [.init(id: "veto", title: "Pursuits", rows: rows)]
        if detail { return ([], keyed) }
        let needs = snapshot.board?.waiting.face.section(id: "needs-you", title: "Needs you")
        return ([needs, deskReminders(snapshot, selected: selected)].compactMap { $0 }, keyed)
    }

    private func deskReminders(_ snapshot: DeskPageSnapshot, selected: String?) -> PartFace.Section {
        guard snapshot.nagConfigError == nil else {
            return .init(id: "reminders", title: "Reminders", style: .note,
                rows: [.init(id: "reminders-unavailable", title: "Reminder settings could not be read.", tone: .attention)])
        }
        let config = snapshot.nagConfig
        let muted = config.isMuted(now: snapshot.now)
        func remind(_ kind: String, _ id: String? = nil) -> PartFace.Call {
            var args: [String: PartFace.Value] = ["scope_kind": .string(kind)]
            if let id { args["scope_id"] = .string(id) }
            return .init("desk.remind", args)
        }
        func nag(_ action: String, until: String? = nil) -> PartFace.Call {
            var args: [String: PartFace.Value] = ["action": .string(action)]
            if let until { args["until"] = .string(until) }
            return .init("desk.nag", args)
        }
        var rows: [PartFace.Row] = [
            .init(id: "nag:global", title: "Nag me", detail: "Off silences every project's reminders.",
                control: .toggle(config.enabled, call: remind("global"))),
            .init(id: "nag:mute", title: muted ? "Snoozed" : "Snooze",
                value: muted && config.mutedUntil == DeskNagConfig.indefiniteMuteSentinel ? "Indefinitely" : nil,
                at: muted && config.mutedUntil != DeskNagConfig.indefiniteMuteSentinel
                    ? config.muteEnd.map(NativeTimestampFormat.fractionalZulu) : nil,
                actions: muted ? [.init(id: "unmute", label: "Wake up", call: nag("unmute"))]
                    : [.init(id: "mute:indefinitely", label: "Indefinitely", call: nag("mute"))]),
        ]
        if !muted {
            rows += DeskDeferPreset.allCases.map { preset -> PartFace.Row in
                let day = preset.day(from: snapshot.now)
                return PartFace.Row(id: "nag:mute:" + preset.rawValue, title: "Snooze until",
                    at: DeskSequencing.parseDeferStamp(day).map(NativeTimestampFormat.fractionalZulu),
                    actions: [.init(id: "mute:" + preset.rawValue, label: "Snooze", call: nag("mute", until: day))])
            }
        }
        let lanes = DeskNagPanelModel.lanes(items: snapshot.boardItems, config: config)
        rows += lanes.map {
            .init(id: "nag:project:" + $0.project, title: $0.project, detail: "\($0.itemCount) open \($0.itemCount == 1 ? "item" : "items")",
                control: .toggle($0.enabled, call: remind("project", $0.project)))
        }
        if let item = snapshot.boardItems.first(where: { $0.handle == selected }) {
            let enabled = config.scopes.first { $0.kind == .item && $0.id == item.handle }?.enabled == true
            rows.append(.init(id: "nag:item:" + item.handle, title: "Just this item", detail: item.title,
                control: .toggle(enabled, call: remind("item", item.handle))))
        }
        let state: String
        if !config.enabled { state = "Reminders are off." }
        else if muted {
            let until = config.mutedUntil == DeskNagConfig.indefiniteMuteSentinel ? nil : config.muteEnd
            state = until.map { "Reminders are snoozed until " + $0.formatted(.dateTime.month(.abbreviated).day()) + "." }
                ?? "Reminders are snoozed until you wake them."
        } else {
            let quiet = lanes.filter { !$0.enabled }.count
            state = "Reminders are on" + (quiet > 0 ? "; \(quiet) \(quiet == 1 ? "project is" : "projects are") quiet." : ".")
        }
        return .init(id: "reminders", title: "Reminders", style: .values,
            footer: state + " " + (muted ? "I'm still tracking; nothing will ping."
                : DeskNagPanelModel.summary(config, items: snapshot.boardItems, now: snapshot.now)), rows: rows, folded: true)
    }

    private func deskKeys(_ snapshot: DeskPageSnapshot, selected: String?, chosen: String?, detail: Bool) -> JSONValue {
        var keys: [String: JSONValue] = [:]
        func key(_ id: String, open: String? = nil, _ actions: [PageKeyAction] = []) {
            var entry: [String: JSONValue] = [:]
            if let open, PartFace.isLink(open) { entry["open"] = .string(open) }
            if !actions.isEmpty { entry["actions"] = .array(actions.map(\.json)) }
            if !entry.isEmpty { keys[id] = .object(entry) }
        }
        let waiting = snapshot.board?.waiting.face ?? WaitingFace()
        func acts(_ item: DeskItem) -> [PageKeyAction] {
            Self.deskItemActions(item).filter { $0.id != "reply" || waiting.approval(over: item.handle) == nil }
        }
        if !detail {
            key("desk:refresh", [.calls("refresh", "desk.refresh")])
            key("piece:" + BoardDocument.tableRef, [PageKeyAction(id: "pop-out", doors: ["mac"],
                call: PartFace.Call("pane.show", ["view": .string("table")]))])
            key("desk:find-item", [.mac("find-item", opens: DeskMacPlace.findItem.link)])
            key("desk:new-task", [.mac("new-task", opens: DeskMacPlace.newTask.link)])
            key("desk:made", [PageKeyAction(id: "made", doors: ["phone"], open: PageFaceKey.madeLinks)])
            key("desk:research", [.mac("research", opens: DeskMacPlace.research.link)])
            let rooms = WorkConversation.opened(snapshot.boardItems.map(\.handle), dataRoot: dataRoot)
            for item in snapshot.boardItems {
                let page = "page:desk/" + item.handle
                if let room = rooms[item.handle] { key(item.handle, open: "chat:" + room, acts(item) + [PageKeyAction(id: "details", open: page)]) }
                else { key(item.handle, open: page, acts(item)) }
            }
            if let overview = snapshot.overview {
                for row in overview.now + overview.recentlyDone {
                    if row.reference.kind == .desk { key(row.id, open: "page:desk/" + row.reference.id) }
                }
            }
            for job in snapshot.agentJobs.items {
                let row = WorkOverviewRead.executionID(job)
                key(row, [.mac("inspect", opens: DeskMacPlace.inspect(row).link)])
            }
            for bot in snapshot.timedBots { key("timer-bot:" + bot.id.uuidString, open: "page:bots/" + bot.id.uuidString) }
            for bot in snapshot.missedBots { key("missed-bot:" + bot.id.uuidString, open: "page:bots/" + bot.id.uuidString) }
        }
        guard let handle = selected else { return .object(keys) }
        key("desk-selection", [.mac("board", opens: DeskMacPlace.board.link)])
        if handle.hasPrefix("execution:") {
            guard let job = snapshot.agentJobs.items.first(where: { WorkOverviewRead.executionID($0) == handle }) else { return .object(keys) }
            return .object(keys.merging(deskWorkKeys(job)) { _, new in new })
        }
        guard let item = snapshot.items.first(where: { $0.handle == handle }) else { return .object(keys) }
        key("chosen", open: chosen)
        if let room = WorkConversation.opened([handle], dataRoot: dataRoot)[handle] { key("work-conversation", open: "chat:" + room) }
        for blocker in snapshot.plan.byHandle[item.handle]?.effectiveBlockers ?? [] where snapshot.items.contains(where: { $0.handle == blocker }) {
            key("blocker:" + blocker, open: "page:desk/" + blocker)
        }
        for ref in item.refs {
            if let made = DeskPiece.makeRef(ref) {
                key("ref:" + ref.refId, open: PageFaceKey.madeLink(made), [.mac("copy-reference", opens: DeskMacPlace.copy(ref.refId).link)])
                continue
            }
            switch DeskRefAffordance.action(for: ref) {
            case .open(let url, _) where PartFace.isLink("url:" + url): key("ref:" + ref.refId, open: "url:" + url)
            case .open, .copy: key("ref:" + ref.refId, [.mac("copy-reference", opens: DeskMacPlace.copy(ref.refId).link)])
            }
        }
        guard snapshot.boardItems.contains(where: { $0.handle == handle }) else { return .object(keys) }
        let actions = acts(item)
        key("item-action:work", actions)
        for action in actions { key("item-action:" + action.id, [action]) }
        if !item.status.isTerminal {
            for preset in DeskDeferPreset.allCases {
                key("item-action:defer:" + preset.rawValue, [.calls("defer:" + preset.rawValue, "desk.defer",
                    ["handle": .string(item.handle), "until": .string(preset.day(from: snapshot.now))])])
            }
            let add = PartFace.Call("desk.add", ["parent": .string(item.handle), "kind": .string(DeskKind.plan.rawValue),
                                                 "project": .string(item.project)])
            let steps = snapshot.boardItems.filter { $0.parent == item.handle }.count
            keys["add-step:" + String(steps)] = .object(["submit": .object(["add": .object(add.input)])])
        }
        for step in snapshot.boardItems where step.parent == item.handle {
            var moves: [PageKeyAction] = []
            if !step.status.isTerminal, step.status != .now {
                moves.append(.calls("start", "desk.set_status", ["handle": .string(step.handle), "status": .string(DeskStatus.now.rawValue)]))
            }
            if !step.status.isTerminal { moves.append(Self.closeAction(step)) }
            key("step:" + step.handle, open: "page:desk/" + step.handle, moves)
        }
        return .object(keys)
    }

    private func deskFacts(_ snapshot: DeskPageSnapshot, pieces: DeskPieceShelf, liveError: String?, scheduleError: String?,
                           scheduleRead: Bool, scheduleCurrent: Bool, detail: String?,
                           readingSources: inout [String: [String]]) -> [String: JSONValue] {
        let now = snapshot.now
        let evidence = snapshot.board?.movement.evidence ?? [:]
        let studio = MakeStudio(dataRoot: dataRoot)
        let onUser = snapshot.board?.onUser ?? []
        let live = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
        let members = detail.map { handle in snapshot.boardItems.filter { $0.parent == handle } } ?? snapshot.boardItems
        let items: [JSONValue] = members.map { item -> JSONValue in
            let rest = live.contains(item.workSession) ? nil : OwnWork.rest(item)
            let timing = MyQueueReady.deskTiming(item, at: snapshot.now)
            let closed = item.closedAt.flatMap(UserDisplayFormatters.parseISOTimestamp)
            var plan = JSONValue.null
            let sequence = snapshot.plan.byHandle[item.handle]
            let deferred = sequence?.isDeferred ?? DeskSequencing.isDeferred(item, now: now)
            if let sequenced = sequence {
                plan = .object(["done": .int(Int64(sequenced.doneCount)), "total": .int(Int64(sequenced.totalCount)),
                                "blockers": .array(sequenced.effectiveBlockers.map(JSONValue.string)), "cycle": .bool(sequenced.blockedByCycle),
                                "deferred": .bool(sequenced.isDeferred), "ready": .bool(sequenced.isReady)])
            }
            return .object([
                "handle": .string(item.handle), "alias": .string(item.alias), "kind": .string(item.kind.rawValue),
                "status": .string(item.status.rawValue), "project": .string(item.project), "title": .string(item.title),
                "summary": faceText(timing ?? rest ?? item.summary), "origin": .string(item.origin.rawValue), "parent": faceText(item.parent),
                "laneOf": faceText(item.laneOf), "updatedAt": .string(item.updatedAt), "openedAt": .string(item.openedAt),
                "closedToday": .bool(closed.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false),
                "closedDay": faceText(closed.map(DeskClock.dayStamp)), "upkeep": .bool(item.project == BodyQueue.project),
                "requiresOwnerInput": .bool(onUser.contains(item.handle)), "deferred": .bool(deferred),
                "activity": .string(DeskMovementPresentation.activity(item, evidence: evidence[item.handle], deferred: deferred, now: now).rawValue),
                "waitingOn": faceText(item.waitingOn), "waitIssue": faceText(DeskWaitReading.waitIssue(item, dataRoot: dataRoot)), "blockedReason": faceText(item.blockedReason),
                "blockedOn": .array(item.blockedOn.map(JSONValue.string)), "lastNote": faceText(item.notes.last?.text),
                "parked": .bool(snapshot.rows.parked.contains(item.handle)), "plan": plan,
                "pieces": .array(item.refs.compactMap { pieces.facts($0, studio: studio, opened: false) }),
            ])
        }
        let presets: [JSONValue] = DeskDeferPreset.allCases.map { preset -> JSONValue in
            .object(["id": .string(preset.rawValue),
                     "at": faceText(DeskSequencing.parseDeferStamp(preset.day(from: now)).map(NativeTimestampFormat.fractionalZulu))])
        }
        if detail != nil {
            return ["detail": .bool(true), "items": .array(items), "deferPresets": .array(presets)]
        }
        let activity: JSONValue = switch snapshot.rows.activity {
        case .rows(let content): .object(["state": .string("rows"), "stale": .bool(content.isStale), "reason": .null])
        case .quiet: .object(["state": .string("quiet"), "stale": .null, "reason": .null])
        case .unavailable(let reason): .object(["state": .string("unavailable"), "stale": .null, "reason": .string(reason)])
        }
        func overviewRows(_ rows: [WorkOverviewRow], omitted: Int) -> JSONValue {
            .object(["omitted": .int(Int64(omitted)), "rows": .array(rows.map { row -> JSONValue in
                .object(["id": .string(row.id), "kind": .string(row.reference.kind.rawValue), "ref": .string(row.reference.id),
                         "title": .string(row.title), "summary": .string(row.summary), "state": .string(row.stateLabel(at: now)),
                         "at": .string(row.updatedAt),
                         "day": faceText(UserDisplayFormatters.parseISOTimestamp(row.updatedAt).map(DeskClock.dayStamp))])
            })])
        }
        let overview: JSONValue = snapshot.overview.map { reading -> JSONValue in
            .object(["now": overviewRows(reading.now, omitted: reading.omittedNow),
                     "recentlyDone": overviewRows(reading.recentlyDone, omitted: reading.omittedRecentlyDone)])
        } ?? .null
        let jobs: [JSONValue] = snapshot.agentJobs.items.map { job -> JSONValue in
            let row = WorkOverviewRead.row(for: job)
            if !row.summary.isEmpty {
                let sources = WorkOverviewRead.sources(for: job, within: 360)
                if !sources.isEmpty { readingSources[row.id] = sources }
            }
            return .object(["id": .string(row.id), "title": .string(row.title), "summary": .string(row.summary),
                            "state": .string(row.stateLabel(at: now)), "at": .string(row.updatedAt),
                            "terminal": .bool(job.state.isTerminal), "ending": faceText(Self.jobEnding(job)),
                            "day": .string(DeskClock.dayStamp(job.endedAt ?? job.updatedAt)), "needsYou": .bool(WorkOverviewRead.needsUser(job))])
        }
        let timed: [JSONValue] = snapshot.timedBots.map { bot -> JSONValue in
            .object(["id": .string(bot.id.uuidString), "name": .string(bot.name), "line": .string(bot.line),
                     "at": faceText(bot.nextRun.map(NativeTimestampFormat.fractionalZulu))])
        }
        let missed: [JSONValue] = snapshot.missedBots.map { bot -> JSONValue in
            .object(["id": .string(bot.id.uuidString), "name": .string(bot.name), "line": .string(bot.line),
                     "at": .string(NativeTimestampFormat.fractionalZulu(bot.dueAt))])
        }
        let timers: [JSONValue] = snapshot.times.map { time -> JSONValue in
            let interval = time.rhythm.flatMap(SchedulerJobNormalizer.rhythmInterval).map { JSONValue.int(Int64($0)) } ?? .null
            let once = time.rhythm == nil ? "Once at \(time.next.formatted(date: .abbreviated, time: .shortened))." : nil
            return .object(["id": .string(time.id), "name": .string(Self.timerName(time)), "at": .string(NativeTimestampFormat.fractionalZulu(time.next)),
                            "enabled": .bool(true), "once": faceText(once), "intervalSeconds": interval])
        }
        return [
            "day": .string(DeskClock.dayStamp(now)),
            "headline": faceText(snapshot.overview?.headline),
            "loaded": .bool(snapshot.loaded),
            "boardRead": .bool(snapshot.board?.deskState != nil),
            "generatedAt": faceText(snapshot.generatedTs),
            "unavailable": .object([
                "desk": faceText(snapshot.deskUnavailable), "jobs": faceText(snapshot.agentJobs.unavailableReason),
                "reminders": faceText(snapshot.nagConfigError), "helpers": faceText(snapshot.botScheduleError),
                "liveUpdates": faceText(liveError), "schedule": faceText(scheduleError),
                "contacts": .null, "inbox": .null,
                "overview": .array((snapshot.overview?.unavailable ?? []).map(JSONValue.string)),
            ]),
            "scheduleRead": .bool(scheduleRead),
            "scheduleCurrent": .bool(scheduleCurrent),
            "activity": activity,
            "items": .array(items),
            "overview": overview,
            "waiting": (snapshot.board?.waiting.face ?? .init()).facts,
            "jobs": .array(jobs),
            "made": .bool(pieces.made),
            "timedHelpers": .array(timed),
            "missedHelpers": .array(missed),
            "timers": .array(timers),
            "deferPresets": .array(presets),
        ]
    }

    private static func jobEnding(_ job: AgentJob) -> String? {
        switch job.state {
        case .working, .needsYou: nil
        case .done, .delivered: "done"
        case .failed: job.outcomeUnknown ? "unknown" : "failed"
        case .stopped: "stopped"
        }
    }

    static func timerName(_ time: OneClock.Time) -> String {
        let payload = time.payload?.objectValue ?? [:]
        switch time.owner {
        case "part": return "\(payload["part"]?.stringValue ?? time.id) wakes on \(payload["signal"]?.stringValue ?? "its schedule")"
        default: return payload["name"]?.stringValue ?? time.id
        }
    }
}

func faceText(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }
