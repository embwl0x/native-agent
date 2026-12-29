import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `LiveFaces.swift` | `LiveFaces`: the one feeder of live faces (a conversation's pane, a kept page whose notebook declares reads, withdrawn when its notebook declares none; a showing's slot is its own, so an older showing of the page never reads or withdraws a newer one's): while the page is on screen its reads are read again under the app's own read authority by their causes (a signal, the turn record's `turn.step` among them and heard only by a `turn.record` read of the turn that moved, a file, a declared interval held on the one clock; a signalled read, or a turn record's read re-checked on sight, runs once at a time with at most one more owed, its slot taken before its work starts; the bus is heard before any read is checked) and each new answer goes to the face's owner, as does a read that stops answering on its interval and goes stale; unseen, nothing reads, and a page back in sight after its answers aged is drawn again so their ages are true |

actor LiveFaces {
    enum Update: Sendable {
        case redraw
        case answer(String, Outcome, redraw: Bool)
    }

    typealias Changed = @Sendable (Update) async -> Void

    private struct Served {
        let owner: String?
        var reads: [String: Read]
        var results: [String: Outcome]
        let changed: Changed
        var armed = false
        var watches: [Task<Void, Never>] = []
    }

    private let dataRoot: URL
    private let pages: PartFaces
    private let tools: ToolsFacade
    private var served: [String: Served] = [:]
    private var sights: [String: LatestRead] = [:]
    private var answers: [String: LatestRead] = [:]
    private var ticking: Set<String> = []
    private var staled: Set<String> = []
    private var reading: Set<String> = []
    private var owed: Set<String> = []
    private var observers: [NotificationCenter.ObservationToken] = []
    private var order: UInt64 = 0

    init(dataRoot: URL, pages: PartFaces, tools: ToolsFacade) {
        self.dataRoot = dataRoot
        self.pages = pages
        self.tools = tools
    }

    func serve(page: String, owner: String? = nil, reads: [String: Read], results: [String: Outcome], changed: @escaping Changed) async {
        disarm(page)
        answers = answers.filter { !$0.key.hasPrefix(page + "\u{0}") }
        staled = staled.filter { !$0.hasPrefix(page + "\u{0}") }
        served[page] = Served(owner: owner, reads: reads, results: results, changed: changed)
        await sight(page)
    }

    @discardableResult
    func withdraw(page: String, owner: String? = nil) -> [String: Outcome]? {
        guard let ending = served[page], owner == nil || ending.owner == owner else { return nil }
        disarm(page)
        served[page] = nil
        sights[page] = nil
        answers = answers.filter { !$0.key.hasPrefix(page + "\u{0}") }
        staled = staled.filter { !$0.hasPrefix(page + "\u{0}") }
        return ending.results
    }

    func places(_ page: String) -> Bool {
        served.values.contains { $0.armed && $0.reads.values.contains { $0.hears(Read.pagePrefix + page) } }
    }

    func sight(_ page: String) async {
        guard served[page] != nil else { return }
        let gate = sights[page] ?? LatestRead()
        sights[page] = gate
        let pages = self.pages
        _ = await gate.read({ await pages.seen(page) }, publish: { seen in
            if seen { arm(page) } else { disarm(page) }
        })
    }

    func feed(page: String, facts: JSONValue) async throws -> JSONValue {
        guard case .object(var fields) = facts, let declared = fields["reads"] else {
            withdraw(page: page)
            return facts
        }
        let reads = try Read.declaration(declared)
        if served[page]?.reads != reads {
            await serve(page: page, reads: reads, results: [:]) { [weak pages] _ in await pages?.changed(page: page) }
        }
        let now = Date()
        fields["reads"] = Outcome.json(served[page]?.results ?? [:], reads: served[page]?.reads ?? [:], at: now,
                                       beside: .object(fields.filter { $0.key != "reads" }))
        if fields["controls"]?.objectValue == nil { fields["controls"] = .object([:]) }
        fields["now"] = .string(Self.stamp(now))
        return .object(fields)
    }

    private func arm(_ page: String) {
        guard var entry = served[page], !entry.armed else { return }
        entry.armed = true
        for (name, read) in entry.reads {
            for path in read.files {
                let url = NativeAgentWorkspaceRoot.resolveFileEntryPath(NativeAgentWorkspaceRoot.fileSpelling(path), dataRoot: dataRoot)
                entry.watches.append(Task { [weak self] in
                    for await _ in EventDeadlinePhysiology.storeAndFileEvents(paths: [url]) {
                        guard !Task.isCancelled else { return }
                        await self?.reread(page, name)
                    }
                })
            }
        }
        served[page] = entry
        listen()
        let now = Date()
        if entry.results.values.contains(where: { now.timeIntervalSince($0.good ?? $0.at) >= Read.floor }) {
            for (name, read) in entry.reads {
                if let result = entry.results[name], result.error == nil, result.stale(every: read.every, at: now) {
                    staled.insert(page + "\u{0}" + name)
                }
            }
            Task { [changed = entry.changed] in await changed(.redraw) }
        }
        for (name, read) in entry.reads {
            if let every = read.every { hold(page, name, after: every) }
            let result = entry.results[name]
            guard read.caused || result == nil else { continue }
            if let result, now.timeIntervalSince(result.checked) < Read.floor, !TurnRecord.names(read.action) { continue }
            request(page, name)
        }
    }

    private func disarm(_ page: String) {
        guard var entry = served[page], entry.armed else { return }
        for task in entry.watches { task.cancel() }
        entry.watches = []
        entry.armed = false
        served[page] = entry
        let clock = OneClock.at(dataRoot)
        for (name, read) in entry.reads where read.every != nil {
            order += 1
            let id = Self.clockID(page, name), at = order
            Task { await clock.release(held: id, order: at) }
        }
        listen()
    }

    private func hold(_ page: String, _ name: String, after seconds: Double) {
        order += 1
        let id = Self.clockID(page, name), at = order, until = Date().addingTimeInterval(seconds)
        let clock = OneClock.at(dataRoot)
        Task { [weak self] in await clock.hold(id, until: until, order: at) { [weak self] _, _ in await self?.tick(page, name) } }
    }

    private func tick(_ page: String, _ name: String) async {
        guard let entry = served[page], entry.armed, let every = entry.reads[name]?.every else { return }
        hold(page, name, after: every)
        let key = page + "\u{0}" + name
        if let result = entry.results[name], result.error == nil, result.stale(every: every, at: Date()), staled.insert(key).inserted {
            await entry.changed(.redraw)
        }
        guard ticking.insert(key).inserted else { return }
        await reread(page, name)
        ticking.remove(key)
    }

    private func reread(_ page: String, _ name: String) async {
        guard let entry = served[page], entry.armed, let read = entry.reads[name] else { return }
        let key = page + "\u{0}" + name
        let gate = answers[key] ?? LatestRead()
        answers[key] = gate
        let tools = self.tools, pages = self.pages, root = dataRoot
        var news: (changed: Changed, update: Update)?
        _ = await gate.read({
            await read.answer(pages: pages, dataRoot: root) { call in try await tools.pageReply(call, envelope: .native("background:page-read")) }
        }, publish: { answer in
            guard answers[key] === gate, var current = served[page], current.reads[name] == read else { return }
            var outcome = answer.after(current.results[name])
            var redraw = staled.remove(key) != nil
            if let prior = current.results[name], prior.same(as: outcome) {
                var kept = prior
                kept.checked = outcome.checked
                kept.good = outcome.good
                kept.past = outcome.past
                outcome = kept
            } else { redraw = true }
            current.results[name] = outcome
            served[page] = current
            if redraw || current.owner != nil { news = (current.changed, .answer(name, outcome, redraw: redraw)) }
        })
        if let news { await news.changed(news.update) }
    }

    private func listen() {
        let wanted = served.values.contains { $0.armed && $0.reads.values.contains { !$0.signals.isEmpty } }
        if wanted, observers.isEmpty {
            let root = dataRoot.standardizedFileURL.path
            let center = NotificationCenter.default
            observers = [
                center.addObserver(for: AbilityStore.Signalled.self) { [weak self] message in
                    guard URL(fileURLWithPath: message.root).standardizedFileURL.path == root else { return }
                    await self?.signalled([message.signal])
                },
                center.addObserver(for: TurnTracePersistLane.TerminalPersisted.self) { [weak self] _ in
                    await self?.signalled(["turn.ended"])
                },
                center.addObserver(for: TurnRecord.Moved.self) { [weak self] message in
                    guard message.ended || !message.signals.isEmpty, URL(fileURLWithPath: message.root).standardizedFileURL.path == root else { return }
                    await self?.signalled(Set(message.signals), turn: message.turn, ended: message.ended)
                },
                center.addObserver(for: PageFacePublished.self) { [weak self] message in
                    await self?.signalled([Read.pagePrefix + message.page])
                },
            ]
        } else if !wanted, !observers.isEmpty {
            for token in observers { NotificationCenter.default.removeObserver(token) }
            observers = []
        }
    }

    private func signalled(_ signals: Set<String>, turn: String? = nil, ended: Bool = false) {
        for (page, entry) in served where entry.armed {
            for (name, read) in entry.reads where ended || signals.contains(where: read.hears) {
                if let turn, !TurnRecord.names(read.action) || read.args["turn"]?.stringValue != turn { continue }
                request(page, name)
            }
        }
    }

    private func request(_ page: String, _ name: String) {
        let key = page + "\u{0}" + name
        guard reading.insert(key).inserted else {
            owed.insert(key)
            return
        }
        Task { await self.drain(page, name, key: key) }
    }

    private func drain(_ page: String, _ name: String, key: String) async {
        repeat { await reread(page, name) } while owed.remove(key) != nil
        reading.remove(key)
    }

    private static func clockID(_ page: String, _ name: String) -> String { "live:" + page + ":" + name }

    isolated deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        for entry in served.values { for task in entry.watches { task.cancel() } }
    }
}
