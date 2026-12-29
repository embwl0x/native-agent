import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import Observation
import NativeAgentCore
import Synchronization
import ProviderRouting
import os
// Blueprint: | `ContactThreadReadouts.swift` | Root-scoped contact and independent helper watches: an act is read for only when it names a contact or is a helper's run, a saved conversation only when it is a contact's, its newest page only while someone looks at that contact's thread, and all of it once they read further back; checked in-memory publication feeds the Helpers face |

@MainActor @Observable
final class ContactFlightReadout {
    @ObservationIgnored var flight: AgentContactFlight?
    var structure: AgentContactFlight?
    var partial: String?
    var hasPartial = false

    func update(_ value: AgentContactFlight?) {
        flight = value
        let text = value?.partial
        if partial != text { partial = text }
        if hasPartial != (text != nil) { hasPartial = text != nil }
        var shape = value
        if var live = shape?.live {
            live.partial = nil
            live.partialChars = 0
            live.partialTruncated = false
            live.lastActivityAt = live.startedAt
            live.firstActivityAt = nil
            shape?.live = live
        }
        if structure != shape { structure = shape }
    }
}

@MainActor @Observable
public final class ContactThreadReadouts {
    public nonisolated let dataRoot: URL
    @ObservationIgnored private var contactsWatch: Task<Void, Never>?
    @ObservationIgnored private let contactRead = LatestRead()
    @ObservationIgnored private var helpersWatch: Task<Void, Never>?
    @ObservationIgnored private let helpersRead = LatestRead()
    @ObservationIgnored private weak var helperEngine: NativeAgentEngine?
    struct HelpersDidChange: NotificationCenter.MainActorMessage {
        typealias Subject = NSURL
        let root: URL
    }

    private nonisolated let contactOwner: ContactListFacade

    public nonisolated init(dataRoot: URL, contacts: ContactListFacade) {
        self.dataRoot = dataRoot
        self.contactOwner = contacts
    }

    public func start() {
        if contactsWatch == nil { restartContacts() }
    }

    public func refreshContacts() async throws {
        loaded = false
        contactRefreshError = nil
        restartContacts()
        try await prepareContactsForCapture()
    }

    public func prepareContactsForCapture() async throws {
        start()
        let changes = Observations { (self.loaded, self.contactRefreshError) }
        for await (loaded, issue) in changes {
            try Task.checkCancellation()
            if let issue { throw PartCallError(code: "contacts_unavailable", message: issue) }
            if loaded { return }
        }
        throw CancellationError()
    }

    private func restartContacts() {
        contactsWatch?.cancel()
        let root = dataRoot, ids = helpers.map(\.id)
        contactsWatch = Task { [weak self] in
            await Self.watch(root: root, helpers: ids) { [weak self] in self }
        }
    }

    deinit { contactsWatch?.cancel(); helpersWatch?.cancel() }

    public private(set) var contacts: [AgentContactPresentation] = []
    public private(set) var lines: [String: [AgentContactThreadLine]] = [:]
    public private(set) var waiting: Set<String> = []
    public private(set) var unread: [String: String] = [:]
    public private(set) var ledgerIssue: String?
    var latestFlights: [String: AgentContactFlight] { flights }
    @ObservationIgnored private var flights: [String: AgentContactFlight] = [:]
    @ObservationIgnored private var flightSlots: [String: ContactFlightReadout] = [:]
    public private(set) var helpers: [BotsShelfRecord] = [] {
        didSet {
            if contactsWatch != nil, oldValue.map(\.id) != helpers.map(\.id) { restartContacts() }
        }
    }
    private var reach: [String: AgentContactThreads.Reach] = [:]
    @ObservationIgnored private var further: Set<String> = []
    @ObservationIgnored private var looks: [UUID: String] = [:]
    @ObservationIgnored private var looked: @MainActor () -> Void = {}
    public private(set) var loaded = false
    public private(set) var contactRefreshError: String?
    public private(set) var running: Set<UUID> = []
    public private(set) var helpersLoaded = false
    public private(set) var helpersRefreshError: String?
    public private(set) var helpersUnattended: Bool?

    static func helperPaths(_ root: URL) -> [URL] {
        ["bots/definitions", "bots/shelf-index.json", "bots/run-queue.json", "clock/times.json", "bots/missed-runs.json", "bots/last-events.json",
         "workflows/approvals/requests.json", "trust/policy.json", "providers", "providers/surfaces.json", "providers/active.json",
         "codex_home/auth.json", "codex_home/models_cache.json"]
            .map { root.appendingPathComponent($0) }
    }

    func startHelpers(engine: NativeAgentEngine) {
        guard helpersWatch == nil else { return }
        helperEngine = engine
        let root = dataRoot
        helpersWatch = Task { [weak self] in
            await EventDeadlinePhysiology.refreshOnChanges(paths: Self.helperPaths(root),
                notifications: [BotRunQueue.DidChange.name, ShelfStore.DidChange.name, ChatGPTAccountModelRefresh.DidRefresh.name,
                    .NSSystemTimeZoneDidChange, .NSSystemClockDidChange], directoryFiles: engine.pageDirectoryFiles) { [weak self] in
                _ = await self?.refreshHelpers()
            }
        }
    }

    @discardableResult public func refreshHelpers() async -> Bool {
        let root = dataRoot
        let result = await helpersRead.read {
            do {
                guard let engine = helperEngine else {
                    throw PartCallError(code: "helpers_owner_unavailable", message: "The helper owner has not started. Reopen Helpers after launch.")
                }
                var unattended: Bool?
                var records = try await engine.botsShelfRead { unattended = $0 }
                var checkedModels: [[String?]: Result<ProviderTurnChoice, Error>] = [:]
                for index in records.indices {
                    let bot = records[index].definition
                    if let problem = bot.modelChoiceProblem {
                        records[index].modelChoiceIssue = problem
                        continue
                    }
                    let key: [String?] = bot.modelPinned == true ? [bot.provider, bot.model, bot.reasoningEffort] : []
                    let result: Result<ProviderTurnChoice, Error>
                    if let checked = checkedModels[key] {
                        result = checked
                    } else {
                        do { result = .success(try await BotChatContract.choice(for: bot, dataRoot: root)) }
                        catch { result = .failure(error) }
                        checkedModels[key] = result
                    }
                    switch result {
                    case .success(let choice): records[index].choice = choice
                    case .failure(let error): records[index].modelChoiceIssue = String(describing: error)
                    }
                }
                return Result<([BotsShelfRecord], Bool?), Error>.success((records, unattended))
            } catch { return .failure(error) }
        } publish: { result in
            let changed: Bool
            switch result {
            case .success(let (records, unattended)):
                changed = helpers != records || helpersUnattended != unattended || !helpersLoaded || helpersRefreshError != nil
                if helpers != records { helpers = records }
                running = Set(records.filter { $0.running || $0.queued }.map(\.id))
                helpersUnattended = unattended
                helpersLoaded = true
                helpersRefreshError = nil
            case .failure(let error):
                let problem = UserFacingError.message(error, action: "read helpers")
                changed = helpersRefreshError != problem
                helpersRefreshError = problem
            }
            if changed { NotificationCenter.default.post(HelpersDidChange(root: root), subject: root as NSURL) }
        }
        if case .success = result { return true }
        return false
    }

    private typealias Snapshot = AgentContactThreads.Snapshot
    private typealias ContactRead = (Snapshot, AgentContactThreads.Delta?)

    public func issue(for id: String) -> String? { unread[id] ?? (id.hasPrefix("bot:") ? ledgerIssue : nil) }

    public nonisolated static func key(_ helper: UUID) -> String { AgentContactThreads.key(helper) }

    private func slot(_ id: String) -> ContactFlightReadout {
        if let slot = flightSlots[id] { return slot }
        let slot = ContactFlightReadout()
        flightSlots[id] = slot
        return slot
    }

    public func flight(for id: String) -> AgentContactFlight? {
        let slot = slot(id)
        _ = slot.structure
        _ = slot.hasPartial
        return slot.flight
    }

    public func partial(for id: String) -> String? { slot(id).partial }

    public func look(at contact: String, by looker: UUID) {
        looks[looker] = contact
        if !isRead(contact) { looked() }
    }

    func lookFurther(at contact: String) {
        further.insert(contact)
        if !isWhole(contact) { looked() }
    }

    public func lookAway(_ looker: UUID) {
        guard let contact = looks.removeValue(forKey: looker) else { return }
        if !looks.values.contains(contact) { further.remove(contact) }
    }

    func isRead(_ contact: String) -> Bool { reached(contact, .page) }

    func isWhole(_ contact: String) -> Bool { reached(contact, .whole) }

    private func reached(_ contact: String, _ wanted: AgentContactThreads.Reach) -> Bool {
        loaded && (reach[contact].map { $0 >= wanted } == true || !contacts.contains { $0.id == contact })
    }

    func thread<Reading: Sendable>(_ contact: String, whole: Bool = false, _ read: @MainActor () -> Reading) async -> Reading {
        start()
        let looker = UUID()
        look(at: contact, by: looker)
        if whole { lookFurther(at: contact) }
        defer { lookAway(looker) }
        for await settled in Observations({ (whole ? self.isWhole(contact) : self.isRead(contact)) || self.contactRefreshError != nil }) where settled { break }
        return read()
    }

    private static func watch(root: URL, helpers ids: [UUID], projection: @MainActor () -> ContactThreadReadouts?) async {
        var last: Snapshot
        do {
            guard let owner = projection() else { return }
            last = Snapshot(contacts: owner.contacts, lines: owner.lines, waiting: owner.waiting, unread: owner.unread, ledgerIssue: owner.ledgerIssue,
                            flights: owner.flights)
        }
        let paths = ["agents/peers.json", AgentConversationStore.relativePath, "agents/discovery.json", "agents/recipes/", "bots/definitions",
                     "bots/shelf-index.json", "bots/run-queue.json", "agents/local-health.json"]
            + ids.map { "bots/\($0.uuidString)/run.lock" }
        let events = await EventDeadlinePhysiology.readEvents(paths: paths.map { root.appendingPathComponent($0) },
            directoryFiles: { directory in
                if directory.standardizedFileURL == root.appendingPathComponent("bots/definitions", isDirectory: true).standardizedFileURL {
                    return try BotDefinitionStore(dataRoot: root).definitionFiles()
                }
                return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
            })
        let talkEvents = await EventDeadlinePhysiology.readEvents(paths: [DataRootPaths.chatSessionIndex(in: root)])
        let (ticks, tick) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let pending = Mutex((full: true, live: false, doors: true, talked: false))
        let files = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await _ in events.stream {
                        pending.withLock { $0.full = true; $0.doors = true }
                        tick.yield()
                    }
                }
                for await _ in talkEvents.stream {
                    pending.withLock { $0.talked = true }
                    tick.yield()
                }
                group.cancelAll()
            }
        }
        let experienceChanges = Task {
            for await experience in await ExperienceStore.at(root).rows() where Self.namesContact(experience) {
                pending.withLock { $0.full = true }
                tick.yield()
            }
        }
        let receipts = NotificationCenter.default.addObserver(for: AgentMessageStanding.Moved.self) { _ in
            pending.withLock { $0.full = true }
            tick.yield()
        }
        let moved = NotificationCenter.default.observeSynchronously(for: AgentConversationLives.DidChange.self) {
            pending.withLock { $0.live = true }
            tick.yield()
        }
        let ended = NotificationCenter.default.observeSynchronously(for: BotRunQueue.DidChange.self) {
            pending.withLock { $0.full = true; $0.doors = true }
            tick.yield()
        }
        let helpersChanged = NotificationCenter.default.addObserver(for: HelpersDidChange.self) { _ in
            pending.withLock { $0.full = true; $0.doors = true }
            tick.yield()
        }
        let dotChanged = NotificationCenter.default.observeSynchronously(for: ChatGPTDotIPCTransport.DidChange.self) {
            pending.withLock { $0.full = true; $0.doors = true }
            tick.yield()
        }
        projection()?.looked = {
            pending.withLock { $0.full = true }
            tick.yield()
        }
        tick.yield()
        await withTaskCancellationHandler {
            for await _ in ticks {
                guard let owner = projection() else { break }
                guard !Task.isCancelled else { break }
                guard pending.withLock({ $0.full || $0.live || $0.talked }) else { continue }
                let first = !owner.loaded
                let retry = owner.contactRefreshError != nil
                let (wasFull, wereDoors, live, talked) = pending.withLock { state in
                    defer { state = (false, false, false, false) }
                    return (state.full || first || retry, state.doors || first || retry, state.live, state.talked)
                }
                var full = wasFull, doors = wereDoors
                if talked, !doors {
                    let now = await Task.detached { try? AgentContactThreads.standing(root: root) }.value
                    if now == nil || now != last.standing { (full, doors) = (true, true) }
                    guard full || live else { continue }
                }
                let result = await owner.contactRead.read {
                    do { return Result<ContactRead, Error>.success(try await Task.detached(priority: .userInitiated) { [last, full, doors, contactOwner = owner
                        .contactOwner,
                        looked = Dictionary(owner.looks.values.map { ($0, owner.further.contains($0)) }, uniquingKeysWith: { $1 })] in
                        if !full, let flights = try AgentContactThreads.readFlights(root: root, last: last) {
                            var next = last
                            next.flights = flights
                            return (next, AgentContactThreads.changes(from: last, to: next))
                        }
                        let next = try await AgentContactThreads.read(root: root, contacts: contactOwner,
                            refreshDoors: doors || !full, extent: .looked(looked), last: last)
                        return (next, AgentContactThreads.changes(from: last, to: next))
                    }.value) }
                    catch { return .failure(error) }
                } publish: { result in
                    switch result {
                    case .success(let (next, delta)):
                    let changed = delta != nil || !owner.loaded || owner.contactRefreshError != nil
                    if let delta {
                        if let value = delta.contacts { owner.contacts = value }
                        if let value = delta.lines { owner.lines = value }
                        if let value = delta.waiting { owner.waiting = value }
                        if let value = delta.unread { (owner.unread, owner.ledgerIssue) = (value.contacts, value.ledger) }
                        if let value = delta.flights {
                            for id in Set(owner.flights.keys).union(value.keys) where owner.flights[id] != value[id] {
                                owner.slot(id).update(value[id])
                            }
                            owner.flights = value
                        }
                    }
                    if owner.reach != next.reach { owner.reach = next.reach }
                    if !owner.loaded { owner.loaded = true }
                    if owner.looks.values.contains(where: { !(owner.further.contains($0) ? owner.isWhole($0) : owner.isRead($0)) }) { owner.looked() }
                    owner.contactRefreshError = nil
                    if changed { ContactsDidChange(root: root).post() }
                    case .failure(let error):
                        let problem = UserFacingError.message(error, action: "refresh conversations")
                        guard owner.contactRefreshError != problem else { return }
                        owner.contactRefreshError = problem
                        ContactsDidChange(root: root).post()
                    }
                }
                if case .success(let (next, _)) = result {
                    last = next
                }
            }
        } onCancel: { tick.finish() }
        files.cancel()
        await events.cancel()
        await talkEvents.cancel()
        experienceChanges.cancel()
        NotificationCenter.default.removeObserver(receipts)
        NotificationCenter.default.removeObserver(moved)
        NotificationCenter.default.removeObserver(ended)
        NotificationCenter.default.removeObserver(helpersChanged)
        NotificationCenter.default.removeObserver(dotChanged)
    }

    private nonisolated static func namesContact(_ experience: Experience) -> Bool {
        experience.addressedTo.contains { $0.hasPrefix("bot:") || $0.hasPrefix("agent:") && $0 != "agent:self" }
    }

    public nonisolated static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "#>-* "))
    }
}
