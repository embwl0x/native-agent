import SenseCore
import MindCore
import MacNerves
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import AppKit
// Blueprint: | `PartWakeCoordinator.swift` | Index part wakes and watched reads, deliver signals and retain held work until settlement |

actor PartWakeCoordinator {
    static let shared = PartWakeCoordinator()
    static let session = "parts"
    var index: [String: [AbilityStore.File]]?
    struct FileWatch {
        let task: Task<Void, Never>
        let ready: ScopedWaiter
        let activate: ScopedWaiter
        var reading: Result<(evidence: JSONValue, events: FileChangeEvents), SenseFailure>?
        var reservations = 0
        var ended = false
    }
    var watches: [String: FileWatch] = [:]
    var unavailableFileWatches: [String: (words: String, since: Date)] = [:]
    var intentionFiles: Set<String> = []
    private var observedReads: Set<String> = []
    private let intentionRead = LatestRead()
    private var deskObservation: Task<Void, Never>?
    private var runs: [UUID: (part: String, source: Bool, task: Task<Void, Never>)] = [:]
    private var tails: [String: UUID] = [:]
    private var messageObservers: [NotificationCenter.ObservationToken] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var workspaceCenter: NotificationCenter?
    var lifecycle: UUID?
    private var stopped = false
    private var lastSignalledPresence: Bool?
    private var waiting: [String: UUID] = [:]
    private var fileInputs: [UUID: [String: JSONValue]] = [:]
    private var heldBack: [String: (signal: String, part: String?, payload: [String: JSONValue], origin: AbilityStore.WakeOrigin, delivery: UUID?)] = [:]
    private var autonomyWatch: Task<Void, Never>?
    private var retiringWatches: [UUID: Task<Void, Never>] = [:]
    private var posts: [UUID: Task<Void, Never>] = [:]
    private var scheduledThrough: [UUID: (clock: String, through: Date)] = [:]

    private func post(_ happening: Happening, dataRoot: URL) {
        let id = UUID()
        let posting = Attention.post(happening, dataRoot: dataRoot)
        posts[id] = Task {
            await posting.value
            posts[id] = nil
        }
    }

    func retireWatch(_ task: Task<Void, Never>?, cancel: Bool = true) {
        guard let task else { return }
        if cancel { task.cancel() }
        let id = UUID()
        retiringWatches[id] = Task {
            await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            self.retiringWatches.removeValue(forKey: id)
        }
    }

    func start(dataRoot: URL) async {
        guard lifecycle == nil, !stopped, !Task.isCancelled else { return }
        let epoch = UUID(), launch = Date()
        lifecycle = epoch
        let root = dataRoot.standardizedFileURL
        let center = NotificationCenter.default
        messageObservers.append(center.addObserver(for: AbilityStore.Signalled.self) { message in
            guard message.root == root.path else { return }
            await Self.shared.signalled(message.signal, only: message.part, message.payload, dataRoot: root, epoch: epoch, origin: message.origin)
        })
        messageObservers.append(center.addObserver(for: TurnTracePersistLane.TerminalPersisted.self) { message in
            let row = message.row
            guard await Self.holdsDetail(seq: row.seq, turn: row.turnID, kind: row.kind, dataRoot: root) else { return }
            var wake: [String: JSONValue] = ["turn_id": .string(row.turnID), "outcome": .string(row.kind),
                "seq": .int(row.seq), "session_id": row.sessionID.map(JSONValue.string) ?? .null]
            if let steer = row.agent { wake["agent"] = .string(steer) }
            await Self.shared.signalled("turn.ended", except: row.part, wake, dataRoot: root, epoch: epoch)
        })
        messageObservers.append(center.addObserver(for: AbilityStore.DidChange.self) { _ in
            await Self.shared.refresh(dataRoot: root, epoch: epoch)
        })
        reindex(dataRoot: root)
        let desk = DeskStore(dataRoot: root)
        let deskChanges = EventDeadlinePhysiology.storeAndFileEvents(paths: [desk.opsPath, desk.basePath])
        deskObservation = Task {
            for await _ in deskChanges {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                await self.refreshIntentions(dataRoot: root, epoch: epoch)
            }
        }
        await refreshIntentions(dataRoot: root, epoch: epoch)
        guard lifecycle == epoch, !Task.isCancelled else { return }
        messageObservers.append(center.addObserver(for: MacPersonInput.PresenceChanged.self) { message in
            await Self.shared.presence(idle: message.idleSeconds, dataRoot: root, epoch: epoch)
        })
        MacPersonInput.start()
        if let transition = PersonPresence.read(dataRoot: root).transition {
            await NativeAgentEngine.cognitionRuntime(for: root)?.rhythmPresenceChanged(here: transition.here)
            await NativeAgentEngine.cognitionRuntime(for: root)?.carriedPresenceChanged()
        }
        guard lifecycle == epoch, !Task.isCancelled else { return }
        messageObservers.append(center.addObserver(for: PhoneSenseHistory.Changed.self) { message in
            await Self.shared.phonePresence(source: message.source, at: message.timestamp, dataRoot: root, epoch: epoch)
        })
        let workspace = await MainActor.run { NSWorkspace.shared.notificationCenter }
        guard lifecycle == epoch, !Task.isCancelled else { return }
        workspaceCenter = workspace
        for (name, awake) in [(NSWorkspace.didWakeNotification, true), (NSWorkspace.willSleepNotification, false)] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: nil) { _ in
                let at = Date()
                Task { await Self.shared.awake(awake, at: at, dataRoot: root, epoch: epoch) }
            })
        }
        messageObservers.append(center.addObserver(for: NetworkSense.Changed.self) { message in
            await Self.shared.network(message.isUp, at: message.at, dataRoot: root, epoch: epoch)
        })
        _ = NetworkSense.isUp
        messageObservers.append(center.addObserver(for: ChromeTabTaken.self) { taken in
            await Self.shared.tabTaken(taken, dataRoot: root, epoch: epoch)
        })
        do { try await AbilityStore(dataRoot: root).settleInterruptedWakes(before: launch) }
        catch { nativeLog("[wake] wakes cut off by the last quit were not settled: %@", error.localizedDescription) }
        await deliver("resumed", [:], dataRoot: root, epoch: epoch)
    }

    private func presence(idle: Double, dataRoot: URL, epoch: UUID) async {
        guard lifecycle == epoch, !Task.isCancelled else { return }
        let reading = PersonPresence.read(dataRoot: dataRoot)
        guard let transition = reading.transition else { return }
        await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.rhythmPresenceChanged(here: transition.here)
        guard lifecycle == epoch, !Task.isCancelled else { return }
        if let current = PersonPresence.read(dataRoot: dataRoot).transition {
            postPresence(current, payload: ["idle_seconds": .double(idle)], dataRoot: dataRoot)
        }
        await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.carriedPresenceChanged()
    }

    private func phonePresence(source: String?, at: Date?, dataRoot: URL, epoch: UUID) async {
        guard lifecycle == epoch, !Task.isCancelled else { return }
        let reading = PersonPresence.read(dataRoot: dataRoot)
        if let transition = reading.transition {
            await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.rhythmPresenceChanged(here: transition.here)
        }
        guard lifecycle == epoch, !Task.isCancelled else { return }
        let current = PersonPresence.read(dataRoot: dataRoot)
        if source == "motion", let at, let transition = current.transition, transition.here == false, transition.since == at {
            postPresence(transition, payload: ["source": .string("phone motion")], dataRoot: dataRoot)
        }
        await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.carriedPresenceChanged()
    }

    private func postPresence(_ transition: (here: Bool, since: Date), payload: [String: JSONValue], dataRoot: URL) {
        guard lastSignalledPresence != transition.here else { return }
        lastSignalledPresence = transition.here
        let signal = transition.here ? "person.here" : "person.away"
        AbilityStore(dataRoot: dataRoot).signal(signal, payload)
        let happening = Happening(.world, subject: "person", door: "presence",
            words: transition.here ? "The user is back at the Mac." : "The user stepped away.",
            once: signal + ":" + String(Int(transition.since.timeIntervalSince1970)), signal: signal)
        post(happening, dataRoot: dataRoot)
    }

    private func network(_ up: Bool, at: Date, dataRoot: URL, epoch: UUID) {
        guard lifecycle == epoch, !Task.isCancelled else { return }
        let signal = up ? "network.up" : "network.down"
        AbilityStore(dataRoot: dataRoot).signal(signal, ["is_up": .bool(up)])
        post(Happening(.world, subject: "mac:network", door: "mac",
            words: up ? "The Mac's network is up." : "The Mac's network is down.",
            once: "mac:network:\(up):" + String(at.timeIntervalSince1970), signal: signal), dataRoot: dataRoot)
    }

    private func tabTaken(_ taken: ChromeTabTaken, dataRoot: URL, epoch: UUID) {
        guard lifecycle == epoch, !Task.isCancelled else { return }
        let signal = "chrome.tab_taken"
        var payload: [String: JSONValue] = ["tab_id": .int(taken.tabID), "reason": .string(taken.reason)]
        if let host = taken.host { payload["host"] = .string(host) }
        AbilityStore(dataRoot: dataRoot).signal(signal, payload)
        let happening = Happening(.world, subject: SenseNewsBoard.subject(senseID: "builtin-chrome", observing: String(taken.tabID)), door: "chrome",
            words: "The user took your Chrome tab \(taken.tabID)" + (taken.host.map { " (" + $0 + ")" } ?? "") + ".",
            once: signal + ":" + String(taken.tabID) + ":" + taken.at, signal: signal)
        post(happening, dataRoot: dataRoot)
    }

    private func awake(_ awake: Bool, at: Date, dataRoot: URL, epoch: UUID) async {
        guard lifecycle == epoch else { return }
        post(Happening(.world, subject: "mac:awake", door: "mac",
            words: awake ? "The Mac woke up." : "The Mac is going to sleep.",
            once: "mac:awake:\(awake):" + String(at.timeIntervalSince1970)), dataRoot: dataRoot)
        let here = awake ? PersonPresence.read(dataRoot: dataRoot).transition?.here : nil
        await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.rhythmAwakeChanged(awake: awake, here: here)
    }

    func stop(forGood: Bool = true) async {
        if forGood { stopped = true }
        lifecycle = nil
        for token in messageObservers { NotificationCenter.default.removeObserver(token) }
        messageObservers.removeAll()
        for observer in workspaceObservers { workspaceCenter?.removeObserver(observer) }
        workspaceObservers.removeAll()
        workspaceCenter = nil
        for watch in watches.values { retireWatch(watch.task) }
        watches.removeAll()
        unavailableFileWatches.removeAll()
        retireWatch(deskObservation); deskObservation = nil
        intentionRead.write { intentionFiles = []; observedReads = [] }
        let admitted = runs.values.map(\.task)
        for task in admitted { task.cancel() }
        tails.removeAll(); waiting.removeAll(); fileInputs.removeAll(); heldBack.removeAll(); scheduledThrough.removeAll()
        retireWatch(autonomyWatch); autonomyWatch = nil
        index = nil
        let posting = Array(posts.values)
        await settle { for task in admitted + posting { await task.value } }
        while !retiringWatches.isEmpty {
            let watches = Array(retiringWatches.values)
            for watch in watches { watch.cancel() }
            await settle { for watch in watches { await watch.value } }
        }
    }

    func signalled(_ signal: String, only: String? = nil, except: String? = nil,
                           _ payload: [String: JSONValue], dataRoot: URL, epoch: UUID, fileEdge: FileChangeEvents.Change? = nil,
                           origin: AbilityStore.WakeOrigin = .signal) async {
        guard lifecycle == epoch, !Task.isCancelled else { return }
        if let fileEdge, payload["available"] != .bool(true), await fileEdge.isSelfWrite { return }
        guard lifecycle == epoch, !Task.isCancelled else { return }
        await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.carriedSignal(signal, payload: payload)
        await deliver(signal, only: only, except: except, payload, dataRoot: dataRoot, epoch: epoch, origin: origin)
    }

    func scheduled(_ signal: String, part: String, clock: String, at instant: Date, dataRoot: URL) async throws -> Task<Void, Never>? {
        guard let epoch = lifecycle, !stopped, !Task.isCancelled else { throw CancellationError() }
        guard let index else { throw PersistenceCoreError.ioFailure("The part catalog is unreadable, so \(clock) cannot be handed to \(part).") }
        guard index[Self.indexedSignal(signal, dataRoot: dataRoot)]?.contains(where: { $0.id == part }) == true else { return nil }
        return await deliver(signal, only: part, [:], dataRoot: dataRoot, epoch: epoch, origin: .schedule, scheduled: (clock: clock, through: instant))
    }

    @discardableResult
    private func deliver(_ signal: String, only: String? = nil, except: String? = nil,
                         _ payload: [String: JSONValue], dataRoot: URL, epoch: UUID, origin: AbilityStore.WakeOrigin = .signal,
                         delivery: UUID? = nil, scheduled: (clock: String, through: Date)? = nil) async -> Task<Void, Never>? {
        guard lifecycle == epoch, !Task.isCancelled else { return nil }
        if signal == "sense.source.changed", let part = only,
           case .string(let slot)? = payload["slot"],
           case .string(let value)? = payload["generation"], let generation = UUID(uuidString: value) {
            let key = part + "\u{0}" + slot + "\u{0}" + value
            let id = UUID()
            guard waiting[key] == nil else { return nil }
            waiting[key] = id
            let previous = tails[part].flatMap { runs[$0]?.task }
            let task = Task.detached(priority: .utility) {
                await self.runSource(part, key: key, id: id, epoch: epoch, previous: previous,
                                     slot: slot, generation: generation, dataRoot: dataRoot)
            }
            runs[id] = (part, true, task)
            tails[part] = id
            return nil
        }
        let indexed = signal == "app.installed" && payload["scriptable"] == .bool(true)
            ? AbilityStore.scriptableInstall : Self.indexedSignal(signal, dataRoot: dataRoot)
        let parts = (index?[indexed] ?? []).filter { (only == nil || $0.id == only) && $0.id != except }
        let hold = index == nil && ["held", "resumed"].contains(signal)
        guard hold || !parts.isEmpty else { return nil }
        let fileNews = signal.hasPrefix("file.changed:") && payload["changed"] != nil
        var identity = fileNews ? payload.filter { !["path", "changed", "changed_more", "skipped_symbolic_links"].contains($0.key) } : payload
        let jointSignal = AbilityStore.bodyJointSignals.contains(signal)
        if jointSignal { identity["generation"] = nil }
        let news = (fileNews ? indexed : signal) + ((try? JSONValue.object(identity).serialize(pretty: false)) ?? "")
        if hold {
            heldBack[(only ?? "") + "\u{0}" + news] = (signal, only, payload, origin, delivery)
            return nil
        }
        var handed: Task<Void, Never>?
        var input = payload
        input["signal"] = .string(signal)
        input["at"] = .string(NativeTimestampFormat.plainZulu(Date()))
        for file in parts {
            let key = file.id + "\u{0}" + news
            let id = UUID()
            let wakeDelivery = delivery ?? id
            if let pending = waiting[key] {
                if fileNews, let earlier = fileInputs[pending] {
                    fileInputs[pending] = Self.mergeFileNews(earlier, input, watched: Self.watchedURL(signal, dataRoot: dataRoot).path)
                }
                if let scheduled {
                    let through = max(scheduledThrough[pending]?.through ?? scheduled.through, scheduled.through)
                    scheduledThrough[pending] = (clock: scheduled.clock, through: through)
                    handed = runs[pending]?.task
                }
                continue
            }
            waiting[key] = id
            if fileNews { fileInputs[id] = input }
            if let scheduled { scheduledThrough[id] = scheduled }
            let previous = tails[file.id].flatMap { runs[$0]?.task }
            let task = Task {
                defer { self.finished(file.id, id: id, key: key, epoch: epoch) }
                await previous?.value
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                let input = self.fileInputs.removeValue(forKey: id) ?? input
                self.begin(key, id: id)
                var claim = self.scheduledThrough.removeValue(forKey: id)
                repeat {
                    let refusal = await UnattendedWork.refusal(dataRoot: dataRoot)
                    guard self.lifecycle == epoch, !Task.isCancelled else { return }
                    if self.index == nil, ["held", "resumed"].contains(signal) {
                        return self.holdBack(key, signal, part: file.id, payload, dataRoot: dataRoot, epoch: epoch,
                                             origin: origin, delivery: wakeDelivery)
                    }
                    guard let current = self.index?[indexed]?.first(where: { $0.id == file.id }) else { return }
                    if let scheduled = claim {
                        claim = nil
                        do {
                            let store = AbilityStore(dataRoot: dataRoot)
                            guard try await store.claimScheduledWake(part: current.id, clock: scheduled.clock,
                                through: scheduled.through, delivery: wakeDelivery) else { return }
                        } catch {
                            return nativeLog("[wake] %@ could not claim %@: %@", file.id, scheduled.clock, error.localizedDescription)
                        }
                    }
                    var wakeInput = input
                    if jointSignal, !current.wakes.contains(signal) { wakeInput["signal"] = .string("body.changed") }
                    if let refused = refusal {
                        if ["held", "resumed"].contains(signal) {
                            self.holdBack(key, signal, part: file.id, payload, dataRoot: dataRoot, epoch: epoch,
                                          origin: origin, delivery: wakeDelivery)
                        }
                        let wake = "wake-" + UUID().uuidString.lowercased()
                        let turn = Turn(dataRoot: dataRoot, id: wake, run: wake, session: Self.session)
                            .with(\.envelope, .native("wake:" + current.id)).with(\.verifiedSessionID, Self.session).with(\.partID, current.id)
                            .with(\.abilityRunSource, .wake(part: current.id, origin: origin, delivery: wakeDelivery))
                        let result = if current.kind == .part {
                            await Self.receipt(refused, call: ["action": .string("authored." + current.id)], turn: turn, dataRoot: dataRoot)
                        } else { refused }
                        await Self.settleWake(current.id, origin: origin, delivery: wakeDelivery, result: result, dataRoot: dataRoot)
                        TurnTraceBus.fire(TurnTraceEvent(turnId: wake, kind: "part.wake", sessionId: Self.session, surface: "chat",
                            payload: .object(["part": .string(current.id), "input": .object(wakeInput), "result": result]), turn: turn))
                        return nativeLog("[wake] %@ did not wake %@: unattended work refused (see part.wake)", signal, file.id)
                    }
                    await Self.run(current, input: wakeInput, dataRoot: dataRoot, origin: origin, delivery: wakeDelivery)
                    guard self.lifecycle == epoch, !Task.isCancelled else { return }
                    let waited = await OwnedProgramRunner.waitedForSlot(file.id, dataRoot: dataRoot, deadline: nil)
                    guard self.lifecycle == epoch, !Task.isCancelled, waited else { return }
                } while true
            }
            runs[id] = (file.id, false, task)
            tails[file.id] = id
            handed = task
        }
        return handed
    }

    private func runSource(_ part: String, key: String, id: UUID, epoch: UUID,
                           previous: Task<Void, Never>?, slot: String, generation: UUID, dataRoot: URL) async {
        defer { finished(part, id: id, key: key, epoch: epoch) }
        await previous?.value
        guard lifecycle == epoch, !Task.isCancelled else { return }
        begin(key, id: id)
        let allowed = await UnattendedWork.allowed(dataRoot: dataRoot)
        guard lifecycle == epoch, !Task.isCancelled else { return }
        if allowed {
            do {
                try await SensesHub.shared.waitUntilReady()
                guard lifecycle == epoch, !Task.isCancelled else { return }
                guard let runner = SensesHub.shared.runner else {
                    throw SenseFailure(code: "source_unavailable", message: "The sense runner is not installed.")
                }
                await runner.sourceChanged(slot: slot, generation: generation)
            } catch is CancellationError { return }
            catch { nativeLog("[wake] source wake unavailable for %@: %@", part, error.localizedDescription) }
        } else {
            holdBack(key, "sense.source.changed", part: part,
                     ["slot": .string(slot), "generation": .string(generation.uuidString)], dataRoot: dataRoot, epoch: epoch)
        }
    }

    private func begin(_ key: String, id: UUID) {
        if waiting[key] == id { waiting.removeValue(forKey: key) }
    }

    private func finished(_ part: String, id: UUID, key: String, epoch: UUID) {
        runs.removeValue(forKey: id)
        fileInputs.removeValue(forKey: id)
        scheduledThrough.removeValue(forKey: id)
        guard lifecycle == epoch else { return }
        begin(key, id: id)
        if tails[part] == id { tails.removeValue(forKey: part) }
    }

    private static func holdsDetail(seq: Int64, turn: String, kind: String, dataRoot: URL) async -> Bool {
        guard seq > 0 else { return false }
        do {
            let read = try await TurnTracePersistLane(dataRootOverride: dataRoot)
                .events(.init(subjects: [turn], kinds: [kind], after: seq - 1, limit: 1))
            return read.isClean && read.lastSeq == seq && read.events.first?.turnId == turn
        } catch {
            nativeLog("part wake detail %lld could not be read: %@", seq, error.localizedDescription)
            return false
        }
    }

    private static func mergeFileNews(_ earlier: [String: JSONValue], _ later: [String: JSONValue], watched: String) -> [String: JSONValue] {
        guard case .array(let first)? = earlier["changed"], case .array(let next)? = later["changed"] else { return later }
        var merged = later
        merged["path"] = earlier["path"] == later["path"] ? earlier["path"] : .string(watched)
        let changes = first + next
        merged["changed"] = .array(Array(changes.prefix(50)))
        var more = Int64(max(0, changes.count - 50))
        for payload in [earlier, later] {
            if case .int(let omitted)? = payload["changed_more"] { more += omitted }
        }
        merged["changed_more"] = more > 0 ? .int(more) : nil
        return merged
    }

    private func holdBack(_ key: String, _ signal: String, part: String, _ payload: [String: JSONValue], dataRoot: URL, epoch: UUID,
                          origin: AbilityStore.WakeOrigin = .signal, delivery: UUID? = nil) {
        heldBack[key] = (signal, part, payload, origin, delivery)
        guard autonomyWatch == nil else { return }
        let policy = dataRoot.appendingPathComponent("trust/policy.json")
        autonomyWatch = Task {
            let changes = FileChangeEvents(paths: [policy])
            for await _ in changes.stream {
                if await UnattendedWork.allowed(dataRoot: dataRoot) { break }
            }
            changes.cancel()
            guard self.lifecycle == epoch, !Task.isCancelled else { return }
            self.retireWatch(self.autonomyWatch, cancel: false)
            self.autonomyWatch = nil
            await self.releaseHeld(dataRoot: dataRoot, epoch: epoch)
        }
    }

    private func releaseHeld(dataRoot: URL, epoch: UUID) async {
        retireWatch(autonomyWatch); autonomyWatch = nil
        let pending = heldBack
        heldBack.removeAll()
        for wake in pending.values {
            guard lifecycle == epoch, !Task.isCancelled else { return }
            await deliver(wake.signal, only: wake.part, wake.payload, dataRoot: dataRoot, epoch: epoch,
                          origin: wake.origin, delivery: wake.delivery)
        }
    }

    static func watchedURL(_ signal: String, dataRoot: URL) -> URL {
        ExistingCornersSourceProvider.watchPath(String(signal.dropFirst("file.changed:".count)), dataRoot: dataRoot)
    }
    static func indexedSignal(_ signal: String, dataRoot: URL) -> String {
        signal.hasPrefix("file.changed:") ? "file.changed:" + watchedURL(signal, dataRoot: dataRoot).path : signal
    }

    func changed(_ signal: String, agent: String? = nil, dataRoot: URL) async {
        guard lifecycle != nil, observedReads.contains(signal), !Task.isCancelled else { return }
        let payload: [String: JSONValue] = agent.map { ["agent": .string($0)] } ?? [:]
        await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.carriedSignal(signal, payload: payload, watchOnly: true)
    }

    @discardableResult
    func refreshIntentions(dataRoot: URL, epoch: UUID) async -> Result<Set<String>, Error> {
        await intentionRead.read({ () -> Result<Set<String>, Error> in
            do {
                let state = try await DeskStore(dataRoot: dataRoot).liveState()
                let now = Date()
                var signals = Set<String>()
                for item in state.items {
                    for signal in MyQueue.readSignals(item, at: now) { signals.insert(Self.indexedSignal(signal, dataRoot: dataRoot)) }
                    guard let entry = MyQueue.entry(item) ?? MyQueue.causalEntry(item) else { continue }
                    for name in MyQueue.signals(entry.step, at: now) where entry.step.watch != nil || name.hasPrefix("file.changed:") {
                        signals.insert(Self.indexedSignal(name, dataRoot: dataRoot))
                    }
                }
                return .success(signals)
            } catch { return .failure(error) }
        }, publish: { result in
            guard lifecycle == epoch, !Task.isCancelled else { return }
            switch result {
            case .success(let signals):
                intentionFiles = signals.filter { $0.hasPrefix("file.changed:") }
                observedReads = signals.subtracting(intentionFiles)
            case .failure(let error):
                intentionFiles = []
                observedReads = []
                nativeLog("[wake] intention file watches stopped: Desk does not read (%@)", error.localizedDescription)
            }
            updateFileWatches(dataRoot: dataRoot)
        })
    }

    @discardableResult
    func refresh(dataRoot: URL, epoch: UUID) async -> String? {
        guard lifecycle == epoch, !Task.isCancelled else { return nil }
        let unread = index == nil
        let failure = reindex(dataRoot: dataRoot)
        if unread, index != nil, !heldBack.isEmpty { await releaseHeld(dataRoot: dataRoot, epoch: epoch) }
        return failure
    }

    @discardableResult
    private func reindex(dataRoot: URL) -> String? {
        nativeLog("[wake] reindexing part wakes")
        let files: [AbilityStore.File]
        do { files = try AbilityStore(dataRoot: dataRoot).files(includeProposals: false) }
        catch {
            index = nil
            updateFileWatches(dataRoot: dataRoot)
            nativeLog("[wake] part wakes stopped: abilities do not read (%@)", error.localizedDescription)
            return (error as? ToolFailureError ?? AbilityStore(dataRoot: dataRoot).repairFailure(
                source: dataRoot.appendingPathComponent("abilities"), detail: error.localizedDescription)).localizedDescription
        }
        var built: [String: [AbilityStore.File]] = [:]
        for file in files {
            var signals = Set(file.wakes.map { Self.indexedSignal($0, dataRoot: dataRoot) })
            if signals.remove("body.changed") != nil { signals.formUnion(AbilityStore.bodyJointSignals) }
            if signals.contains("app.installed") { signals.insert(AbilityStore.scriptableInstall) }
            for signal in signals {
                built[signal, default: []].append(file)
            }
        }
        defer { updateFileWatches(dataRoot: dataRoot) }
        guard index != built else { return nil }
        index = built
        let live = Set(files.filter { !$0.wakes.isEmpty }.map(\.id))
        for run in runs.values where !run.source && !live.contains(run.part) { run.task.cancel() }
        waiting = waiting.filter { _, id in runs[id].map { $0.source || live.contains($0.part) } ?? false }
        heldBack = heldBack.filter { _, wake in
            wake.signal == "sense.source.changed"
                || (wake.part.map { part in built[Self.indexedSignal(wake.signal, dataRoot: dataRoot)]?.contains(where: { $0.id == part }) == true } ?? true)
        }
        if heldBack.isEmpty { retireWatch(autonomyWatch); autonomyWatch = nil }
        return nil
    }
}
