import Foundation
import Observation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import DeskCore
import MacNerves
import os
// Blueprint: | `TodayReadout.swift` | Observe, coalesce and publish Today source changes |

enum TodayFeed: String, CaseIterable, Hashable, Sendable {
    case clock, approvals, notes, waiting, trials, thinking, moments, dream, schedule, toward, intentions, conversations
}

enum TodayChange: Hashable, Sendable {
    case all
    case feed(TodayFeed)
    case index
    case contacts
    case transcript(String)
}

public actor TodayReadout {
    private weak var engine: NativeAgentEngine?
    private var sources: [TodayFeed: TodaySource] = [:]
    private var conversations = TodayConversations()
    private var pending: Set<TodayChange> = []
    private var reading: Task<Void, Never>?
    private struct Watch: Sendable {
        let paths: Set<URL>
        let task: Task<Void, Never>
    }
    private var watches: [TodayChange: Watch] = [:]
    private var observing = false
    private var tokens: [ObservationNotifications] = []
    private var inboxTask: Task<Void, Never>?
    private var cognitionTask: Task<Void, Never>?
    private var personaTask: Task<Void, Never>?
    private var momentsTask: Task<Void, Never>?
    private var intentionsDeadline: Task<Void, Never>?

    public init() {}

    deinit {
        reading?.cancel()
        watches.values.forEach { $0.task.cancel() }
        tokens.forEach { $0.cancel() }
        inboxTask?.cancel()
        cognitionTask?.cancel()
        personaTask?.cancel()
        momentsTask?.cancel()
        intentionsDeadline?.cancel()
    }

    public func start(engine: NativeAgentEngine) async {
        guard self.engine == nil else { return }
        self.engine = engine
        pending.insert(.all)
        let root = engine.dataRoot
        let changes = await ForPerson.at(root).changes()
        inboxTask = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.changed(.feed(.notes))
            }
        }
        cognitionTask = Task { [weak self, cognitionView = engine.cognitionView] in
            for await _ in await cognitionView.changes() {
                guard !Task.isCancelled else { return }
                await self?.changed(.feed(.toward))
            }
        }
        personaTask = Task { @MainActor [weak self, persona = engine.persona] in
            var previous: String?
            let names = Observations { persona.displayName }
            for await name in names {
                guard !Task.isCancelled else { return }
                if previous != name {
                    previous = name
                    await self?.changed(.feed(.trials))
                }
            }
        }
        momentsTask = Task { [weak self, memory = engine.memory] in
            await memory.observePage(.moments) { [weak self] in await self?.changed(.feed(.moments)) }
        }
        let notificationChanges: [Notification.Name: TodayChange] = [
            .NSSystemTimeZoneDidChange: .all, .NSCalendarDayChanged: .all, .NSSystemClockDidChange: .all,
            TurnTracePersistLane.TerminalPersisted.name: .feed(.thinking),
            TranscriptsFacade.SessionIndexDidChange.name: .index,
            ConnectorFaceChange.PhoneDidChange.name: .feed(.waiting)
        ]
        // Notifications carry invalidations only; non-Sendable notification objects never enter the actor.
        tokens = notificationChanges.map { name, change in
            ObservationNotifications(names: [name]) { [weak self] in Task { await self?.changed(change) } }
        }
        await rewatch([])
        observing = true
        changed(.all)
    }

    /// Owner publications that have no distinct persisted path (Desk's waiting counts) invalidate their dependent facts.
    func waitingChanged() { changed(.feed(.waiting)) }

    private func changed(_ change: TodayChange) {
        pending.insert(change)
        guard observing, let engine, reading == nil else { return }
        reading = Task { [weak self] in
            guard let self else { return }
            await self.drain(engine)
        }
    }

    /// Exact file identities, selected diary entries and symlink chains are held by the shared source observation.
    private func rewatch(_ sessions: [String]) async {
        guard let engine else { return }
        let root = engine.dataRoot
        let fields: [(TodayChange, [String])] = [
            (.feed(.approvals), ["workflows/approvals/requests.json"]),
            (.feed(.trials), ["abilities/state.json"]),
            (.feed(.schedule), ["trust/policy.json", "mind/rhythm.json", "cognition/user_turn.json",
                                "experiences/experiences.sqlite", "experiences/experiences.sqlite-wal"]),
            (.feed(.dream), ["trust/policy.json", "dream_diary/"]),
            (.feed(.intentions), ["desk/desk_ops.jsonl", "desk/desk_ops_base.json"]),
            (.index, ["chat/sessions.json"]),
            (.contacts, ["agents/peers.json"])
        ]
        var selected = Dictionary(uniqueKeysWithValues: fields.map { change, paths in
            (change, Set(paths.map { root.appendingPathComponent($0).standardizedFileURL }))
        })
        for id in sessions {
            guard let safe = NativeAgentChatSessionID.normalizedPathComponent(id) else { continue }
            selected[.transcript(id)] = [root.appendingPathComponent("chat/messages/\(safe).jsonl").standardizedFileURL]
        }
        for (change, paths) in selected where watches[change]?.paths != paths {
            let observation = await EventDeadlinePhysiology.readEvents(paths: Array(paths), directoryFiles: engine.pageDirectoryFiles,
                                                                       fileReading: engine.pageFileReading)
            let previous = watches[change]
            let task = Task { [weak self] in
                for await _ in observation.stream {
                    guard !Task.isCancelled else { break }
                    await self?.changed(change)
                }
                await observation.cancel()
            }
            watches[change] = Watch(paths: paths, task: task)
            previous?.task.cancel()
        }
        for change in watches.keys where selected[change] == nil { watches.removeValue(forKey: change)?.task.cancel() }
    }

    /// An in-flight read finishes; all intervening edges form one next read of the latest source state.
    private func drain(_ engine: NativeAgentEngine) async {
        defer { reading = nil }
        while !pending.isEmpty, !Task.isCancelled {
            var changes = pending
            pending.removeAll()
            if sources[.conversations] == nil { changes.formUnion([.index, .contacts]) }
            var feeds = Set(changes.compactMap { change -> TodayFeed? in
                if case .feed(let feed) = change { return feed }
                return nil
            })
            if changes.contains(.all) { feeds.formUnion(TodayFeed.allCases) }
            feeds.formUnion(TodayFeed.allCases.filter { sources[$0] == nil })
            feeds.insert(.clock)
            if changes.contains(.index) || changes.contains(.contacts) || changes.contains(where: {
                if case .transcript = $0 { return true }; return false
            }) { feeds.insert(.conversations) }
            do {
                let sequence = try await ExperienceStore.at(engine.dataRoot).lastDetailSeq()
                guard let epoch = UInt64(exactly: sequence ?? 0) else {
                    throw PartCallError(code: "invalid_sequence", message: "Today's record position is invalid.")
                }
                var changed = false
                for feed in TodayFeed.allCases where feeds.contains(feed) {
                    try Task.checkCancellation()
                    let began = ContinuousClock.now
                    let source: TodaySource
                    switch feed {
                    case .clock:
                        source = TodaySource(input: ["hour": .int(Int64(Calendar.autoupdatingCurrent.component(.hour, from: Date())))])
                    case .approvals: source = await TodaySource.approvals(engine)
                    case .notes: source = await TodaySource.notes(engine)
                    case .waiting: source = await TodaySource.waiting(engine)
                    case .trials: source = await TodaySource.trials(engine)
                    case .thinking: source = await TodaySource.thinking(engine)
                    case .moments: source = await TodaySource.moments(engine)
                    case .dream: source = await TodaySource.dream(engine)
                    case .schedule: source = await TodaySource.schedule(engine)
                    case .toward: source = await TodaySource.toward(engine)
                    case .intentions:
                        source = await TodaySource.intentions(engine)
                        intentionsDeadline?.cancel()
                        intentionsDeadline = source.deadline.map { deadline in
                            Task { [weak self] in
                                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                                catch { return }
                                await self?.changed(.feed(.intentions))
                            }
                        }
                    case .conversations:
                        var conversations = self.conversations
                        source = try await conversations.read(changes, engine: engine) { [weak self] sessions in
                            await self?.rewatch(sessions)
                        }
                        self.conversations = conversations
                    }
                    let differs = sources[feed] != source
                    ModuleLog.app("[today-source] feed=\(feed.rawValue) duration=\(began.duration(to: .now)) changed=\(differs)", level: .debug)
                    if differs {
                        sources[feed] = source
                        changed = true
                    }
                }
                try Task.checkCancellation()
                let published = await engine.pages.snapshots["today"]
                guard changed || published?.status == .unavailable else { continue }
                let packet = packet(epoch: epoch)
                let began = ContinuousClock.now
                await engine.pages.sourceChanged(id: "today-readout", page: "today", epoch: packet.epoch, input: packet.facts,
                    owed: packet.owed, levers: packet.levers.isEmpty ? nil : packet.levers,
                    keyLevers: packet.keyLevers.isEmpty ? nil : packet.keyLevers, bound: true)
                ModuleLog.app("[today-source] feed=projection duration=\(began.duration(to: .now)) pending=\(pending.count)", level: .debug)
            } catch is CancellationError { return }
            catch {
                let current = await engine.pages.snapshots["today"]
                await engine.pages.sourceChanged(id: "today-readout", page: "today", epoch: current?.sourceEpoch ?? 0, input: .object([:]),
                    unavailable: error.localizedDescription, owed: current?.owed ?? false, levers: current?.levers,
                    keyLevers: current?.keyLevers, bound: true)
            }
        }
    }

    private func packet(epoch: UInt64) -> PartFaces.Packet {
        var input: [String: JSONValue] = [:], keys: [String: JSONValue] = [:], states: [String: JSONValue] = [:]
        var levers: [PartFace.Row] = [], keyed: [PartFace.Row] = [], trials: PartFace.Section?, owed = false, gaps: [String] = []
        for feed in TodayFeed.allCases {
            guard let source = sources[feed] else { continue }
            for (field, value) in source.input where field != "sourceStates" { input[field] = value }
            if let values = source.input["sourceStates"]?.objectValue { states.merge(values) { _, new in new } }
            keys.merge(source.keys) { _, new in new }
            levers += source.levers
            keyed += source.keyed
            if let section = source.trials { trials = section }
            owed = owed || source.owed
            gaps += source.unavailable
        }
        let waiting = sources[.waiting]
        let onDesk = waiting?.waitingCount.flatMap { total in
            waiting?.waitingKinds.map { WorkOverviewRead.waitingOnDesk(total: total, approvals: $0[.approval, default: 0]) }
        }
        let approvals = sources[.approvals]?.approvalCount
        let phoneWaiting = waiting?.phoneWaiting == true
        let notesKnown = states["notes"].map { $0 == .string("available") || $0 == .string("empty") } == true
        var readable = onDesk != nil && approvals != nil && notesKnown && waiting?.phoneKnown == true
        let count: JSONValue
        if let onDesk, let approvals {
            let subtotal = onDesk.addingReportingOverflow(approvals)
            let sum = subtotal.partialValue.addingReportingOverflow(phoneWaiting ? 1 : 0)
            if subtotal.overflow || sum.overflow || sum.partialValue < 0 {
                count = .null
                readable = false
                gaps.append("Waiting count unavailable: the owner's count is outside its valid range.")
            } else { count = .int(Int64(sum.partialValue)) }
        } else { count = .null }
        input["waiting"] = .object(["count": count, "readable": .bool(readable)])
        if let onDesk, approvals != nil {
            let split = WorkOverviewRead.waitingSplit(kinds: waiting?.waitingKinds, onDesk: onDesk)
            let count = split?.items ?? onDesk
            if count > 0 {
                input["waitingDesk"] = WorkOverviewRead.waitingDeskInput(count: count, split: split.map { ($0.items, 0) })
                keys["desk"] = .object(["open": .string("page:desk")])
                owed = true
            }
        }
        input["sourceStates"] = .object(states)
        input["availability"] = .object(["state": .string(gaps.isEmpty ? "available" : "partial"),
                                         "unavailable": .array(gaps.map(JSONValue.string))])
        var characters = Set<String>()
        func collect(_ value: JSONValue) {
            switch value {
            case .string(let text):
                for version in [text, TodayWords.plain(text), text.uppercased()] {
                    for character in version where String(character).utf16.count > 1 { characters.insert(String(character)) }
                }
            case .array(let rows): rows.forEach(collect)
            case .object(let fields): fields.values.forEach(collect)
            default: break
            }
        }
        input.values.forEach(collect)
        let clusters = characters.sorted { left, right in
            left.utf16.count != right.utf16.count ? left.utf16.count > right.utf16.count : left < right
        }
        input["clusters"] = .array(clusters.map(JSONValue.string))
        for (key, open) in [("approvals", "page:today/approvals"), ("inbox", "page:today/inbox"),
                            ("rem", "page:today/cognitionProposals")] {
            keys[key] = .object(["open": .string(open)])
        }
        input["keys"] = .object(keys)
        let decisions = levers.isEmpty ? [] : [PartFace.Section(id: "decisions", title: "Your decisions", style: .list, rows: levers)]
        let answers = keyed.isEmpty ? [] : [PartFace.Section(id: "waiting", title: "Waiting for you", style: .list, rows: keyed)]
        return PartFaces.Packet(facts: .object(input), epoch: epoch, levers: decisions + [trials].compactMap { $0 }, keyLevers: answers, owed: owed)
    }
}
