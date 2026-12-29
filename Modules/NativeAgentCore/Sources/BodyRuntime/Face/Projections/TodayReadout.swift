import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import DeskCore
import EventKit
import MacNerves
import os
// Blueprint: | `TodayReadout.swift` | Observe, coalesce and publish Today source changes, and tell the counts Today's newest news |

enum TodayFeed: String, CaseIterable, Hashable, Sendable {
    case clock, day, plans, waiting, trials, moments, dream, schedule, toward, intentions, conversations, news, endings
}

enum TodayChange: Hashable, Sendable {
    case all
    case feed(TodayFeed)
    case index
    case contacts
    case transcript(String)
}

public actor TodayReadout {
    private(set) weak var engine: NativeAgentEngine?
    private var sources: [TodayFeed: TodaySource] = [:]
    private var readIssue: String?
    var diagnosticRows: [JSONValue] {
        func fault(_ name: String, _ issue: String) -> JSONValue {
            let detail = NativeAppSecretRedactor.redactText(issue)
            return .object(["id": .string("today." + name), "title": .string("Today · " + name),
                            "words": .string(TodayWords.bounded(detail, limit: 1200))])
        }
        var rows = TodayFeed.allCases.compactMap { feed -> JSONValue? in
            guard let issues = sources[feed]?.unavailable, !issues.isEmpty else { return nil }
            return fault(feed.rawValue, issues.joined(separator: "\n"))
        }
        if let readIssue { rows.append(fault("read", readIssue)) }
        return rows
    }

    private var conversations = TodayConversations()
    private var endings = TodayEndings()
    private(set) var endingNotes: [String: Matter] = [:]
    private(set) var told: [String: String] = [:]
    private var pending: Set<TodayChange> = []
    private var reading: Task<Void, Never>?
    private struct Watch: Sendable {
        let paths: Set<URL>
        let task: Task<Void, Never>
    }
    private var watches: [TodayChange: Watch] = [:]
    private var observing = false
    private var tokens: [ObservationNotifications] = []
    private var newsTask: Task<Void, Never>?
    private var endingsTask: Task<Void, Never>?
    private var cognitionTask: Task<Void, Never>?
    private var momentsTask: Task<Void, Never>?
    private var plansTask: Task<Void, Never>?
    private var deadlines: [TodayFeed: Task<Void, Never>] = [:]

    public init() {}

    deinit {
        reading?.cancel()
        watches.values.forEach { $0.task.cancel() }
        tokens.forEach { $0.cancel() }
        newsTask?.cancel()
        endingsTask?.cancel()
        cognitionTask?.cancel()
        momentsTask?.cancel()
        plansTask?.cancel()
        deadlines.values.forEach { $0.cancel() }
    }

    public func start(engine: NativeAgentEngine) async {
        guard self.engine == nil else { return }
        self.engine = engine
        pending.insert(.all)
        let root = engine.dataRoot
        let changes = await ForPerson.at(root).changes(emitInitial: false)
        newsTask = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.changed(.feed(.news))
            }
        }
        let sessions = await Presences.at(root).changes()
        endingsTask = Task { [weak self] in
            for await _ in sessions {
                guard !Task.isCancelled else { return }
                await self?.changed(.feed(.endings))
            }
        }
        cognitionTask = Task { [weak self, cognitionView = engine.cognitionView] in
            for await _ in await cognitionView.changes() {
                guard !Task.isCancelled else { return }
                await self?.changed(.feed(.toward))
            }
        }
        momentsTask = Task { [weak self, memory = engine.memory] in
            await memory.observePage(.moments) { [weak self] in await self?.changed(.feed(.moments)) }
        }
        plansTask = Task { [weak self, memory = engine.memory] in
            await memory.observePage(.plans) { [weak self] in await self?.changed(.feed(.plans)) }
        }
        let notificationChanges: [Notification.Name: TodayChange] = [
            .NSSystemTimeZoneDidChange: .all, .NSCalendarDayChanged: .all, .NSSystemClockDidChange: .all,
            .EKEventStoreChanged: .feed(.day), TranscriptsFacade.SessionIndexDidChange.name: .index,
            MacPersonInput.PresenceChanged.name: .feed(.endings)
        ]
        tokens = notificationChanges.map { name, change in
            ObservationNotifications(names: [name]) { [weak self] in Task { await self?.changed(change) } }
        }
        await rewatch([])
        observing = true
        changed(.all)
    }

    func shownPiece(_ key: String) -> Matter? {
        sources[.news]?.pieces.first { $0.key == key }?.matter
    }

    func piecesChanged(selection: Bool) {
        guard let pieces = sources[.news]?.pieces, pieces.count > (selection ? 1 : 0) else { return }
        changed(.feed(.news))
    }

    func waitingChanged() { changed(.feed(.waiting)) }

    func changed(_ change: TodayChange) {
        pending.insert(change)
        guard observing, let engine, reading == nil else { return }
        reading = Task { [weak self] in
            guard let self else { return }
            await self.drain(engine)
        }
    }

    private func rewatch(_ sessions: [String]) async {
        guard let engine else { return }
        let root = engine.dataRoot
        let fields: [(TodayChange, [String])] = [
            (.feed(.trials), [AbilityStore.runsPath]),
            (.feed(.schedule), ["trust/policy.json", "mind/rhythm.json", "cognition/user_turn.json",
                                "experiences/experiences.sqlite", "experiences/experiences.sqlite-wal"]),
            (.feed(.dream), ["trust/policy.json", "memory/memory.sqlite", "memory/memory.sqlite-wal"]),
            (.feed(.intentions), ["desk/desk_ops.jsonl", "desk/desk_ops_base.json", "clock/times.json"]),
            (.feed(.day), ["security/mac_integration_permissions.json"]),
            (.index, ["chat/sessions.json"]),
            (.feed(.news), ["chat/anchor_pin.json"]),
            (.contacts, ["agents/peers.json"])
        ]
        var selected = Dictionary(uniqueKeysWithValues: fields.map { change, paths in
            (change, Set(paths.map { root.appendingPathComponent($0).standardizedFileURL }))
        })
        for id in sessions {
            guard let safe = NativeAgentChatSessionID.normalizedPathComponent(id) else { continue }
            selected[.transcript(id)] = [DataRootPaths.liveTranscript(safe, in: root).standardizedFileURL]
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

    private func reachedDeadline(_ feed: TodayFeed) {
        guard !Task.isCancelled else { return }
        deadlines[feed] = nil
        changed(.feed(feed))
    }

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
            if changes.contains(.index) || feeds.contains(.intentions) { feeds.insert(.news) }
            do {
                let sequence = try await ExperienceStore.at(engine.dataRoot).lastDetailSeq()
                guard let epoch = UInt64(exactly: sequence ?? 0) else {
                    throw PartCallError(code: "invalid_sequence", message: "Today's record position is invalid.")
                }
                var changed = false, diagnosticsChanged = false
                for feed in TodayFeed.allCases where feeds.contains(feed) {
                    try Task.checkCancellation()
                    let began = ContinuousClock.now
                    let source: TodaySource
                    switch feed {
                    case .clock:
                        source = TodaySource(input: ["hour": .int(Int64(Calendar.autoupdatingCurrent.component(.hour, from: Date())))])
                    case .day: source = await TodaySource.day(engine)
                    case .plans: source = await TodaySource.plans(engine)
                    case .waiting: source = await TodaySource.waiting(engine)
                    case .trials: source = await TodaySource.trials(engine)
                    case .moments: source = await TodaySource.moments(engine)
                    case .dream: source = await TodaySource.dream(engine)
                    case .schedule: source = await TodaySource.schedule(engine)
                    case .toward: source = await TodaySource.toward(engine)
                    case .intentions:
                        source = await TodaySource.intentions(engine)
                    case .conversations:
                        var conversations = self.conversations
                        source = try await conversations.read(changes, engine: engine) { [weak self] sessions in
                            await self?.rewatch(sessions)
                        }
                        self.conversations = conversations
                    case .news: source = await TodaySource.news(engine, titles: conversations.titles, pieces: sources[.intentions]?.pieces ?? [],
                        ended: sources[.intentions]?.ended ?? [:])
                    case .endings:
                        var endings = self.endings
                        source = await endings.read(engine)
                        self.endings = endings
                    }
                    if changes.contains(.all) || deadlines[feed] == nil || source.deadline != sources[feed]?.deadline {
                        deadlines[feed]?.cancel()
                        deadlines[feed] = source.deadline.map { deadline in
                            Task { [weak self] in
                                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                                catch { return }
                                await self?.reachedDeadline(feed)
                            }
                        }
                    }
                    let differs = sources[feed] != source
                    ModuleLog.app("[today-source] feed=\(feed.rawValue) duration=\(began.duration(to: .now)) changed=\(differs)", level: .debug)
                    if differs {
                        if (sources[feed]?.unavailable ?? []) != source.unavailable { diagnosticsChanged = true }
                        sources[feed] = source
                        changed = true
                    }
                }
                try Task.checkCancellation()
                if diagnosticsChanged || readIssue != nil {
                    readIssue = nil
                    await engine.pages.changed(page: "diagnostics")
                }
                let published = await engine.pages.snapshots["today"]
                guard changed || published?.status == .unavailable else { continue }
                let packet = packet(epoch: epoch)
                let began = ContinuousClock.now
                let drawn = await engine.pages.sourceChanged(id: "today-readout", page: "today", epoch: packet.epoch, input: packet.facts,
                    owed: packet.owed, levers: packet.levers.isEmpty ? nil : packet.levers, bound: true,
                    readingSources: packet.readingSources).drawnFace
                told = sources[.news]?.matters ?? [:]
                endingNotes = sources[.endings]?.endingNotes ?? [:]
                await engine.countsFeed.updateNews(drawn?.newsFace)
                ModuleLog.app("[today-source] feed=projection duration=\(began.duration(to: .now)) pending=\(pending.count)", level: .debug)
            } catch is CancellationError { return }
            catch {
                if readIssue != error.localizedDescription {
                    readIssue = error.localizedDescription
                    await engine.pages.changed(page: "diagnostics")
                }
                let current = await engine.pages.snapshots["today"]
                await engine.pages.sourceChanged(id: "today-readout", page: "today", epoch: current?.sourceEpoch ?? 0, input: .object([:]),
                    unavailable: "I couldn't put Today together.", owed: current?.owed ?? false, levers: current?.levers,
                    keyLevers: current?.keyLevers, bound: true, readingSources: current?.readingSources ?? [:])
                await engine.countsFeed.updateNews(nil)
                let receivedChanges = !pending.isEmpty
                pending.formUnion(changes)
                if !receivedChanges { return }
            }
        }
    }

    private func packet(epoch: UInt64) -> PartFaces.Packet {
        var input: [String: JSONValue] = [:], keys: [String: JSONValue] = [:], states: [String: JSONValue] = [:]
        var levers: [PartFace.Section] = [], owed = false, gaps: [String] = [], readingSources: [String: [String]] = [:]
        for feed in TodayFeed.allCases {
            guard let source = sources[feed] else { continue }
            for (field, value) in source.input where field != "sourceStates" { input[field] = value }
            if let values = source.input["sourceStates"]?.objectValue { states.merge(values) { _, new in new } }
            keys.merge(source.keys) { _, new in new }
            if let section = source.lever { levers.append(section) }
            owed = owed || source.owed
            gaps += source.remedies
            readingSources.merge(source.readingSources) { _, new in new }
        }
        input["sourceStates"] = .object(states)
        let complete = gaps.isEmpty && sources.values.allSatisfy { $0.unavailable.isEmpty }
        input["availability"] = .object(["state": .string(complete ? "available" : "partial"),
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
        return PartFaces.Packet(facts: .object(input), epoch: epoch, levers: levers, owed: owed, readingSources: readingSources)
    }
}
