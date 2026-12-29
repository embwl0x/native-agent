import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `Presences.swift` | `Presences`, the one owner of where the other agents' sessions stand: what a session that connects says of itself, filled in by the records each agent keeps, followed before they are read, read again when they change or a process ends, and published once; whether one session still runs or when it last stopped, from what is held; a process that ended is never followed again |

actor Presences {
    struct Reading: Sendable, Equatable {
        var presences: [Presence] = []
        var unread: [String: String] = [:]
        var writing: [String: Presence] = [:]
    }

    enum Stand: Sendable { case running(Date?), stopped(Date) }

    private enum Source: CaseIterable, Sendable { case claude, codex, openRollouts, written }

    private struct Arrival: Sendable {
        let peer: String
        let caller: ContactCaller
        let at: Date
        var client: String?
        var left: Date?
    }

    private struct Watch {
        let source: Source
        let events: SharedFolderEvents
        let task: Task<Void, Never>
    }

    private static let owners = Mutex([URL: Presences]())

    static func at(_ root: URL) -> Presences {
        let key = root.standardizedFileURL
        return owners.withLock { owners in
            if let owner = owners[key] { return owner }
            let owner = Presences(root: key)
            owners[key] = owner
            return owner
        }
    }

    static func shown(to turn: Turn) -> Bool {
        !turn.untrustedSteering && !turn.fileAccessCeiling.noPathfulReads && turn.fileAccessCeiling.invalidMode == nil
    }

    private let root: URL
    private(set) var claudeLook = ClaudeLook()
    var claudeSummaries: [String: Summary] = [:]
    private var codexLook = CodexLook()
    private var codexHome: (contact: AgentPeerContact, folder: URL)?
    private var arrivals: [String: Arrival] = [:]
    private var published = Reading()
    private var unread: [String: String] = [:]
    private var pending: Set<Source> = []
    private var reading: Task<Void, Never>?
    private var looked = false
    private var roster: Task<Void, Never>?
    private var watches: [String: Watch] = [:]
    private var files: (paths: Set<String>, task: Task<Void, Never>?) = ([], nil)
    private var exits: [ContactCaller: any DispatchSourceProcess] = [:]
    private var gone: Set<ContactCaller> = []
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]

    private init(root: URL) { self.root = root }

    func current() async -> Reading {
        await look(Source.allCases)
        return published
    }

    func known() -> Reading { published }

    func work(refresh: Bool = true) async -> Reading {
        if refresh { await look(Source.allCases) }
        var result = published
        if claudeLook.savedUnread { result.unread["Saved Claude Code"] = "Some saved Claude Code exchanges could not be read." }
        result.presences += claudeLook.saved + codexLook.saved
        result.presences += codexLook.presences.filter { $0.launcher != nil }
        return result
    }

    func stand(of session: String) async -> Stand? {
        if !looked { _ = await current() }
        if let here = published.presences.first(where: { $0.session == session }) {
            guard here.standing == .working else { return here.stopped.map(Stand.stopped) }
            let file: URL?
            switch here.known {
            case .recorded(.claude): file = claudeLook.local.transcripts[session]
            case .recorded(.codex): file = codexLook.transcript(session)
            case .chat, .told, .summary: file = nil
            }
            guard let file, let since = here.since,
                  case let .present(_, _, _, seconds, nanos, change, changeNanos)? = SnapshotTailOpLog.fileStamp(file) else { return .running(nil) }
            let modified = Double(seconds) + Double(nanos) / 1e9
            let changed = Double(change) + Double(changeNanos) / 1e9
            return .running(max(since, Date(timeIntervalSince1970: max(modified, changed))))
        }
        if let last = ClaudeLook.date(claudeLook.local.catalog.sessions[session]?.updatedAt) { return .stopped(last) }
        return codexLook.stand(of: session)
    }

    func lines(_ agents: Set<String>, turn: Turn, now: Date) async -> [String: String] {
        let reading = looked ? published : await current(), trust = PeerTrust.read(agents.sorted(), dataRoot: root), shown = Self.shown(to: turn)
        return Dictionary(grouping: reading.presences.filter { agents.contains($0.agent) }, by: \.agent).compactMapValues {
            Presence.line($0, open: shown && trust.ownerTrusts(trust.principal($0[0].agent)), now: now)
        }
    }

    func claude() async throws -> ClaudeSessions.Local {
        await look([.claude])
        if let why = unread[JobDoors.SessionContact.claude.rawValue] { throw JobDoorFailure(why) }
        return claudeLook.local
    }

    func codex() async -> CodexLook {
        await look([.codex])
        return codexLook
    }

    func changes() -> AsyncStream<Void> {
        let id = UUID()
        if !looked { Task { await look(Source.allCases) } }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield()
            continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        }
    }

    private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    func arrived(peer: String, caller: ContactCaller, session: String, client: String?) async {
        guard var arrival = arrivals[session] else {
            arrivals[session] = Arrival(peer: peer, caller: caller, at: Date(), client: client)
            await look([])
            return
        }
        guard let client, client != arrival.client else { return }
        arrival.client = client
        arrivals[session] = arrival
        await look([])
    }

    private func look(_ sources: [Source]) async {
        pending.formUnion(looked ? sources : Source.allCases)
        let task = reading ?? Task { await self.read() }
        reading = task
        await task.value
    }

    private func read() async {
        followRoster()
        repeat {
            let sources = pending
            pending = []
            if sources.contains(.claude) { await readClaude() }
            if !sources.isDisjoint(with: [.codex, .openRollouts]) { await readCodex(moved: sources.contains(.codex)) }
            else if sources.contains(.written), let codexHome {
                codexLook = await codexLook.reading(for: codexHome.contact, in: codexHome.folder)
            }
            looked = true
            publish()
        } while !pending.isEmpty
        reading = nil
    }

    private func readClaude() async {
        let contact = JobDoors.SessionContact.claude
        unread[contact.rawValue] = nil
        guard let peer = try? contact.select(nil, root: root) else {
            claudeLook = ClaudeLook()
            claudeSummaries = [:]
            follow([], .claude)
            return
        }
        follow(ClaudeLook.folders(InstallPaths.current.home), .claude)
        defer { claudeSummaries = claudeSummaries.filter { claudeLook.local.live[$0.key] != nil || claudeLook.local.catalog.sessions[$0.key] != nil } }
        do { claudeLook = try await claudeLook.looked(for: peer, root: root, now: Date()) }
        catch {
            claudeLook = ClaudeLook()
            unread[contact.rawValue] = error.localizedDescription
        }
    }

    private func readCodex(moved: Bool) async {
        let contact = JobDoors.SessionContact.codex
        unread[contact.rawValue] = nil
        codexHome = nil
        guard let peer = try? contact.select(nil, root: root) else {
            codexLook = CodexLook()
            follow([], .codex)
            follow([])
            return
        }
        do {
            let home = try CodexLook.home(peer)
            follow(CodexLook.folders(home), .codex)
            codexLook = try await codexLook.holding(in: home, moved: moved)
            follow(codexLook.followed.union([CodexLook.index(home).path]))
            codexLook = await codexLook.reading(for: peer, in: home)
            codexHome = (peer, home)
        } catch {
            codexLook = CodexLook()
            unread[contact.rawValue] = error.localizedDescription
        }
    }

    private func publish() {
        let recorded = claudeLook.presences + codexLook.presences.filter { $0.launcher == nil }
        var gaps = unread
        if claudeLook.local.unreadRecords > 0 {
            gaps[JobDoors.SessionContact.claude.rawValue] = "\(claudeLook.local.unreadRecords) of Claude Code's running-session records could not be read."
        }
        if codexLook.sessions != nil, !codexLook.isWhole {
            gaps[JobDoors.SessionContact.codex.rawValue] = "Which Codex threads are open, or where one of them stands, could not be read whole."
        }
        var next = Reading(presences: (recorded + told(beside: claudeLook.presences + codexLook.presences)).sorted {
            let first = $0.since ?? .distantPast, second = $1.since ?? .distantPast
            return first == second ? $0.session < $1.session : first > second
        }, unread: gaps)
        if let since = recorded.compactMap(\.questionAt).min() {
            for here in claudeLook.writing(after: since) { next.writing[here.address] = here }
            for here in codexLook.presences + codexLook.saved where here.launcher == nil {
                if let at = here.exchange.writtenAt, at > since { next.writing[here.address] = here }
            }
        }
        followProcesses(next.presences)
        guard next != published else { return }
        Self.tellEndings(from: published.presences, to: next.presences, dataRoot: root)
        published = next
        for observer in observers.values { observer.yield() }
    }

    private func told(beside recorded: [Presence]) -> [Presence] {
        let peers = Set(recorded.map(\.peer))
        let missing = arrivals.filter { _, arrival in
            arrival.left == nil ? !recorded.contains { $0.peer == arrival.peer && $0.process == arrival.caller } : !peers.contains(arrival.peer)
        }
        guard !missing.isEmpty else { return [] }
        let names = Dictionary(((try? AgentPeerStore(dataRoot: root).list()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return missing.compactMap { session, arrival in
            guard let name = names[arrival.peer] else { return nil }
            return Presence(peer: arrival.peer, name: name, session: session, title: Presence.kept(arrival.client, 120),
                            standing: arrival.left == nil ? .unknown : .closed, since: arrival.left ?? arrival.at, known: .told,
                            process: arrival.left == nil ? arrival.caller : nil)
        }
    }

    private func followRoster() {
        guard roster == nil else { return }
        let changes = EventDeadlinePhysiology.storeAndFileEvents(paths: [AgentPeerStore(dataRoot: root).fileURL])
        roster = Task { [weak self] in
            for await _ in changes { await self?.look(Source.allCases) }
        }
    }

    private func follow(_ folders: [URL], _ source: Source) {
        let paths = Set(folders.map { $0.resolvingSymlinksInPath().path })
        for (path, watch) in watches where watch.source == source && !paths.contains(path) { unfollow(path) }
        for path in paths where watches[path] == nil {
            guard let events = SharedFolderEvents(folder: path, since: nil, gathering: 3) else {
                nativeLog("Presences: macOS did not start following %@; it is read when asked", path)
                continue
            }
            let batches = events.batches
            watches[path] = Watch(source: source, events: events, task: Task { [weak self] in
                for await batch in batches {
                    await self?.moved(batch, under: path, source)
                }
            })
        }
    }

    private func moved(_ batch: SharedFolderEvents.Batch, under path: String, _ source: Source) async {
        if batch.went { unfollow(path) }
        let open = source == .codex && batch.changes.allSatisfy { codexLook.holders[$0.path] != nil }
        await look([open ? .openRollouts : source])
    }

    private func unfollow(_ path: String) { watches.removeValue(forKey: path)?.events.cancel() }

    private func follow(_ paths: Set<String>) {
        guard paths != files.paths else { return }
        let changes = paths.isEmpty ? nil : EventDeadlinePhysiology.storeAndFileEvents(paths: paths.map { URL(fileURLWithPath: $0) })
        let task = changes.map { changes in
            Task { [weak self] in
                for await _ in changes { await self?.look([.written]) }
            }
        }
        files.task?.cancel()
        files = (paths, task)
    }

    private func followProcesses(_ presences: [Presence]) {
        let open = Set(presences.filter(\.isOpen).compactMap(\.process) + arrivals.values.filter { $0.left == nil }.map(\.caller))
        gone.formIntersection(open)
        for (process, source) in exits where !open.contains(process) {
            source.cancel()
            exits[process] = nil
        }
        for process in open.subtracting(gone) where exits[process] == nil {
            let source = DispatchSource.makeProcessSource(identifier: process.pid, eventMask: .exit, queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in Task { await self?.exited(process) } }
            exits[process] = source
            source.resume()
            if (try? process.isLive()) == false { Task { await exited(process) } }
        }
    }

    private func exited(_ process: ContactCaller) async {
        guard let source = exits.removeValue(forKey: process) else { return }
        source.cancel()
        gone.insert(process)
        let here = arrivals.filter { $0.value.caller == process && $0.value.left == nil }
        for (session, arrival) in here {
            for (other, earlier) in arrivals where earlier.peer == arrival.peer && earlier.left != nil { arrivals[other] = nil }
            arrivals[session]?.left = Date()
        }
        if !here.isEmpty { HeldSends.publish(dataRoot: root) }
        await look([.claude, .openRollouts])
    }
}
