import Darwin
import Dispatch
import MacNerves
import SenseCore
import Foundation
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `AgentScreen+WorldRead.swift` | Read checked retained world projections and freshness |

extension AgentScreen {
    /// Cache identity: absence and failed metadata are distinct stamps. This stamp is never a source-value or liveness verdict.
    static func stamp(_ url: URL) -> String {
        var info = stat()
        guard unsafe lstat(url.path, &info) == 0 else {
            return url.lastPathComponent + (errno == ENOENT ? " absent" : " unavailable errno=\(errno)")
        }
        return "\(info.st_ino).\(info.st_size).\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    static func stamps(_ dir: URL) throws -> [String] {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { names = [] }
        return [stamp(dir)] + names.map { name in
            stamp(dir.appendingPathComponent(name))
        }
    }

    static func readWorld(workspace: WorkspaceOperation, _ dataRoot: URL, now: Date = Date()) async -> AgentWorld {
        world(workspace: workspace, dataRoot, now: now, observing: true, home: false)
    }

    static func observeHome(workspace: WorkspaceOperation, _ dataRoot: URL) {
        _ = world(workspace: workspace, dataRoot, now: Date(), observing: true, home: true)
    }

    static func retainedWorld(workspace: WorkspaceOperation, _ dataRoot: URL, now: Date) -> AgentWorld {
        world(workspace: workspace, dataRoot, now: now, observing: false, home: true)
    }

    private static func world(workspace: WorkspaceOperation, _ dataRoot: URL, now: Date, observing: Bool, home: Bool) -> AgentWorld {
        let root = dataRoot.standardizedFileURL.path + "\u{0}"
        @Sendable func at(_ path: String) -> URL { dataRoot.appendingPathComponent(path) }
        let reading = WorldReading(root: root, observing: observing)
        readWorldPeople(workspace: workspace, dataRoot: dataRoot, at: at, reading: reading)
        readWorldWork(workspace: workspace, dataRoot: dataRoot, now: now, at: at, reading: reading)
        if reading.world.today?.day != Calendar.current.startOfDay(for: Date()) { reading.world.today = nil }
        guard home else { return reading.world }
        readWorldHome(jobs: workspace.jobs, bodyField: workspace.bodyField, dataRoot: dataRoot, at: at, reading: reading)
        return reading.world
    }

    private final class WorldReading {
        let root: String
        let observing: Bool
        let memo = AgentMemo.shared
        var world = AgentWorld()
        func part<T>(_ key: String, _ paths: @autoclosure @escaping @Sendable () -> [URL], notifications: [Notification.Name] = [],
                     accept: (@Sendable (Notification) -> Bool)? = nil,
                     _ compute: @escaping @Sendable () async throws -> T) -> T? {
            if observing { memo.observe(root + key, paths: paths, notifications: notifications, accept: accept, compute: compute) }
            let kept: (value: Result<T, Error>, current: Bool, at: Date, identity: UUID)? = memo.peek(root + key)
            if let kept {
                world.readings[key] = (kept.identity, kept.at)
                world.oldest = min(world.oldest ?? kept.at, kept.at)
            }
            if kept?.current != true { world.pending.append(key) }
            if kept == nil { world.unread.append(key) }
            switch kept?.value {
            case .success(let value): return value
            case .failure(let error):
                world.pending.removeAll { $0 == key }
                world.unread.append(key)
                world.failures[key] = key + " unavailable: " + error.localizedDescription + ". Repair this source; its previous value is not this reading."
                return nil
            case nil: return nil
            }
        }

        init(root: String, observing: Bool) {
            self.root = root
            self.observing = observing
        }
    }

    private static func files(_ dir: URL, file: String? = nil) -> [URL] {
        // Passive watch reach only. Keep the parent even if enumeration fails, so restoration invalidates the checked owner reading.
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        return [dir] + names.compactMap { name in
            let child = dir.appendingPathComponent(name)
            guard let file else { return child }
            return (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? child.appendingPathComponent(file) : nil
        }
    }

    private static func readWorldPeople(workspace: WorkspaceOperation, dataRoot: URL,
                                        at: @escaping @Sendable (String) -> URL, reading: WorldReading) {
        if let events: [PhonePlaceEvent] = reading.part("phone places", [PhonePlaceHistory.url(dataRoot)], {
            try PhonePlaceHistory.read(dataRoot)
        }) { reading.world.phonePlaces = events }
        if let found: [String: AgentDiscoveryOffer] = reading.part("found", [AgentDiscoveryOffer.url(dataRoot)], {
            try AgentDiscoveryOffer.checkedRead(dataRoot).filter(\.value.open)
        }) { reading.world.found = found }

        typealias People = (records: [AgentConversationRecord], chats: [BridgeChat], answered: [String: Date],
                            handed: Set<String>)
        if let people: People = reading.part("people", [at("agents/conversations.json"), at("chat/sessions.json")]
                + files(at("agents/grok-requests")), notifications: [ChatTranscriptDidChange.name], {
            let all = try workspace.ports.conversations.records(dataRoot: dataRoot, locked: false)
            let handed = Set(all.compactMap { row -> String? in
                guard row.agent.hasPrefix("bot-run:"), row.shownInline == row.operationID + ":" + row.phase,
                      case .string(let entry)? = row.readInput?["message_id"] else { return nil }
                return entry.uppercased()
            })
            let chats = try bridgeChats(dataRoot: dataRoot)
            let answered = try workspace.ports.conversations.answeredRequests(dataRoot: dataRoot).reduce(into: [String: Date]()) {
                if let message = $1.message { $0[message] = $1.modified }
            }
            return (all, chats, answered, handed)
        }) {
            reading.world.records = people.records; reading.world.chats = people.chats; reading.world.answered = people.answered
            reading.world.handed = people.handed
        }
        if let people: (AgentContactIdentity, [Contact], [Contact], [String: BridgeChat]) = reading.part("contacts", [
                at("agents/peers.json"), InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot),
                InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot).appendingPathComponent("claude-bridge"),
                InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot).appendingPathComponent("claude-bridge/bridge.json"),
                InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot).appendingPathComponent("claude-bridge/token"),
                at("chat/messages"), ContactReplyReads.url(dataRoot)],
                notifications: [ChatTranscriptDidChange.name],
                accept: { notification in
                    guard let session = notification.object as? String else { return true }
                    return session.hasPrefix("agent-")
                }, {
            let identity = try AgentContactIdentity(dataRoot: dataRoot)
            let people = contacts(identity: identity)
            let transcripts = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: [:])
            let threads = try Dictionary(uniqueKeysWithValues: people.compactMap { contact in
                try thread(contact, dataRoot: dataRoot, identity: identity, transcripts: transcripts).map { (contact.id, $0) }
            })
            return (identity, people, contacts(identity: identity, mergeIdentities: false), threads)
        }) {
            (reading.world.identity, reading.world.contacts, reading.world.routes, reading.world.threads) = people
        }
        if let jobs: (jobs: [DelegationReadout], allStoresReadable: Bool) = reading.part("delegations",
                DelegationStatusProjector(configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot), dataRoot: dataRoot).watchedPaths, {
            DelegationStatusProjector(configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot), dataRoot: dataRoot).allJobsWithAvailability()
        }) {
            reading.world.jobs = jobs.jobs
            if !jobs.allStoresReadable {
                reading.world.unread.append("delegations")
                reading.world.failures["delegations"] = """
                    Delegation evidence unavailable: inspect the sources from app agent.jobs and repair the unreadable bridge records; retained jobs are only \
                    partial.
                    """
            }
        }
        reading.world.health = reading.part("health", [AgentLocalHealth.url(dataRoot), at("agents/peers.json")],
                notifications: workspace.ports.conversations.healthNotifications, {
            try AgentContactHealth.read(dataRoot: dataRoot)
        }) ?? [:]
    }

    private static func readWorldWork(workspace: WorkspaceOperation, dataRoot: URL, now: Date,
                                      at: @escaping @Sendable (String) -> URL, reading: WorldReading) {
        if let desk: (circulation: DeskCirculation?, live: Set<String>, failure: String?) = reading.part("desk", [at("desk/desk_ops.jsonl"),
                at("desk/desk_ops_base.json"), at("agents/jobs.json")], {
            let store = SwiftNativeDeskStore(dataRoot: dataRoot)
            let circulation: DeskCirculation
            do { circulation = try await store.readCirculation(at: Date(), locked: false) }
            catch {
                return (nil, [], readFailure(error, reason: "desk_unavailable", remedy: Repair.remedy(owner: at("desk").path,
                    nextCall: nil, tap: nil, instruction: ToolFailureError.fileRepairInstruction(at("desk"),
                        shape: """
                            Desk storage failed: \(error.localizedDescription). Inspect desk_ops.jsonl and desk_ops_base.json; recover only retained work \
                            records.
                            """))))
            }
            let live: Set<String>
            do { live = Set(try workspace.jobs.glances().filter(\.working).compactMap(\.desk)) }
            catch {
                return (nil, [], readFailure(error, reason: "jobs_unavailable", remedy: Repair.remedy(owner: at("agents/jobs.json").path,
                    nextCall: nil, tap: nil, instruction: ToolFailureError.fileRepairInstruction(at("agents/jobs.json"),
                        shape: "Your jobs could not be read: \(error.localizedDescription). Repair agents/jobs.json."))))
            }
            return (circulation, live, nil)
        }) {
            reading.world.desk = desk.circulation?.state; reading.world.deskFailure = desk.failure
            if let failure = desk.failure { reading.world.failures["desk"] = failure; reading.world.unread.append("desk") }
            if let circulation = desk.circulation {
                let plan = circulation.sequencingPlan(at: now)
                reading.world.deskPlan = plan
                reading.world.deskBoardCountSummary = circulation.boardCountSummary
                reading.world.split = deskSplit(
                    circulation.state, boardItems: circulation.boardItems, plan: plan, live: desk.live, now: now
                )
            }
        }

        if let bots: ([BotDefinition], [UUID: ShelfEntry]) = reading.part("bots",
                files(at("bots/definitions")) + [at("bots/shelf-index.json")], {
            let definitions = BotDefinitionStore(dataRoot: dataRoot), shelf = ShelfStore(dataRoot: dataRoot)
            let bots = try definitions.listUnlocked()
            let entries = try (bots.isEmpty ? [] : shelf.latestEntriesUnlocked(botIDs: Set(bots.map(\.id))))
            return (bots, Dictionary(entries.map { ($0.botId, $0) }, uniquingKeysWith: { a, _ in a }))
        }) { (reading.world.bots, reading.world.latest) = bots }

        reading.world.approvals = reading.part("approvals", [at("workflows/approvals/requests.json")]) {
            let inbox = SwiftNativeApprovalInbox(root: dataRoot)
            let rows = try inbox.pendingUnlocked()
            return rows.filter { OwnerAttentionPolicy.approvalWaits(status: $0.status, agentOwned: $0.isAgentsOwnDecision) }
                .sorted { ($0.lastRequestedAt ?? $0.createdAt) > ($1.lastRequestedAt ?? $1.createdAt) }
        } ?? []
        reading.world.trials = reading.part("trials", [at("abilities/state.json")]) { try TrialLevers.read(dataRoot: dataRoot) } ?? []
        reading.world.abilityRuns = reading.part("ability runs", [at("abilities/state.json")]) { try AbilityStore(dataRoot: dataRoot).states() } ?? [:]
        // Read memory proposals for the agent's review by the Today page's rule, from the shared store only; cache until the memory database changes.
        if let reviews: (count: Int, capped: Bool) = reading.part("reviews",
                [at("memory/memory.sqlite"), at("memory/memory.sqlite-wal")], {
            guard SwiftNativeMemoryV2.usesDefaultDataRoot(dataRoot) else { return (0, false) }
            let storage = try await SwiftNativeMemoryV2.resolvedStorage(dataRoot: dataRoot)
            let pending = try await storage.listProposals(status: "pending", limit: 100)
            return (pending.filter { SwiftNativeMemoryV2.awaitsReview(content: $0.content, metadata: $0.metadata) }.count,
                    pending.count == 100)
        }) { reading.world.reviews = reviews }
        // Asks read the inbox: its change rereads what it took; the record's change retries an inbox that could not load.
        if let asks: [InboxItemRecord] = reading.part("asks", [], notifications: [HomeFace.ExperiencesChanged.name, ForPerson.DidChange.name], {
            try await ForPerson.at(dataRoot).inbox().filter { $0.id != $0.related_approval_id && $0.requiresOwnerInput }
        }) { reading.world.asksToOpen = asks; reading.world.asks = asks.count; reading.world.newestAsk = asks.first?.title }
        reading.world.running = reading.part("running helpers", [at("bots/run-queue.json")], notifications: [BotRunQueue.DidChange.name]) {
            try BotRunQueue(dataRoot: dataRoot).activeOrQueuedIDs(locked: false)
        } ?? []
        reading.world.today = reading.part("elsewhere", [at("chat/messages"), at("chat/sessions.json"), at("trust/policy.json")],
                notifications: [ChatTranscriptDidChange.name, ChatHistoryIndex.Absorbed.name]) {
            try todayReading(dataRoot: dataRoot)
        }
        // An ability's definition change posts AbilityStore.DidChange.name; its run accounting (abilities/state.json) is not this reading.
        if let senses: SenseReading = reading.part("senses", [at("senses/news/unread.json")]
                + files(at("senses"), file: "state.json") + files(at("tools"), file: "state.json")
                + files(at("skills"), file: "state.json"),
                notifications: [AbilityStore.DidChange.name, SenseNewsBoard.PresentationDidChange.name, SensesHub.DidBecomeReady.name], {
            await sensesReading(workspace: workspace, dataRoot: dataRoot, now: Date())
        }) { reading.world.senses = senses.rows; reading.world.senseFailures = senses.failures }
    }

    private static func readWorldHome(jobs: AgentJobStore, bodyField: BodyField?, dataRoot: URL, at: @escaping @Sendable (String) -> URL, reading: WorldReading) {
        reading.world.profile = reading.part("profile", [at("memory/profile.json")]) {
            try await SwiftNativePersonaEngine.readPersonality(dataRoot: dataRoot)
        }
        reading.world.work = reading.part("work", [at("agents/jobs.json")]) {
            try jobs.glances()
        } ?? []
        reading.world.windows = reading.part("windows", [], notifications: [BodyField.WindowsChanged.name]) {
            try await BodyField.require(bodyField).recentWindows(dataRoot)
        } ?? []
        reading.world.repairs = reading.part("owed", [], notifications: [HomeFace.ExperiencesChanged.name]) {
            try await ExperienceStore.at(dataRoot).committedProjection()
        } ?? []
        reading.world.thoughts = reading.part("thoughts", [], notifications: [HomeFace.ExperiencesChanged.name]) {
            let store = ExperienceStore.at(dataRoot)
            var lines: [AgentWorld.MindLine] = []
            for thought in try await Attention.thoughts(dataRoot: dataRoot).suffix(6).reversed() {
                var attended: [Experience] = []
                for id in thought.thought?.happenings.prefix(3) ?? [] {
                    if let happening = try await store.experience(id) { attended.append(happening) }
                }
                lines.append(.init(thought: thought, attended: attended))
            }
            return lines
        } ?? []
        reading.world.owedToMe = reading.part("owed to me", [], notifications: [HomeFace.ExperiencesChanged.name]) {
            try await Attention.owed(dataRoot: dataRoot).sorted { $0.at > $1.at }
        } ?? []
        reading.world.queueEvidence = reading.part("queue evidence", [at("desk/desk_ops.jsonl"), at("desk/desk_ops_base.json"),
            at("workflows/approvals/requests.json"), at("chat/sessions.json"), at("chat/messages"),
            PhonePlaceHistory.url(dataRoot), PhoneSenseHistory.url(dataRoot)],
            notifications: [HomeFace.ExperiencesChanged.name, ChatTranscriptDidChange.name, MacPersonInput.PresenceChanged.name]) {
            let state = try await SwiftNativeDeskStore(dataRoot: dataRoot).liveStateUnlocked()
            return (state.generatedTs, try await queueContext(items: state.items, dataRoot: dataRoot, now: Date(), ownTurn: false),
                    try await MyQueueReady.conditions(items: state.items, dataRoot: dataRoot))
        }
        reading.world.mailPreviewAllowed = reading.part("mail preview", [at("security/mac_integration_permissions.json")],
            notifications: [MacIntegrationPermissionStore.DidChange.name]) {
            !(try await MacIntegrationPermissionStore(dataRoot: dataRoot).readinessChecked()).operatorReadOff.contains("mail")
        }
    }

    /// What the app can vouch for, and no more: each part is read again when a source it watches signals a change, and a part that is
    /// not being read has had no such signal since. How long ago it was read is not staleness; said as an age, it made the agent read
    /// everything again to be sure. A source that changes without a signal (a clock passing, a file the part does not watch) is not
    /// covered by this line.
    static func freshness(_ world: AgentWorld) -> String {
        (world.oldest == nil ? "Nothing read yet"
            : "Each part is read again when a source it watches signals a change; none has since these were read"
                + (world.pending.isEmpty ? "" : ", except " + world.pending.joined(separator: ", ") + " (being read now)"))
            + (world.failures.isEmpty ? "" : "\n" + world.failures.keys.sorted().compactMap { world.failures[$0] }.joined(separator: "\n"))
    }
}
