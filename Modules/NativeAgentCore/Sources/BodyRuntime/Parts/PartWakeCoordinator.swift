import SenseCore
import MindCore
import MacNerves
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import AppKit
// Blueprint: | `PartWakeCoordinator.swift` | Watch and index sources, deliver wakes and retain held work |

actor PartWakeCoordinator {
    static let shared = PartWakeCoordinator()
    static let session = "parts"
    private var index: [String: [AbilityStore.File]]?
    private struct FileWatch {
        let task: Task<Void, Never>
        let ready: ScopedWaiter
        let activate: ScopedWaiter
        var reading: Result<(evidence: JSONValue, events: FileChangeEvents), SenseFailure>?
        var reservations = 0
        var ended = false
    }
    private var watches: [String: FileWatch] = [:]
    private var unavailableFileWatches: Set<String> = []
    private var intentionFiles: Set<String> = []
    private let intentionRead = LatestRead()
    private var deskObservation: Task<Void, Never>?
    private var runs: [UUID: (part: String, source: Bool, task: Task<Void, Never>)] = [:]
    private var tails: [String: UUID] = [:]
    private var messageObservers: [NotificationCenter.ObservationToken] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var workspaceCenter: NotificationCenter?
    private var lifecycle: UUID?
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

    private func retireWatch(_ task: Task<Void, Never>?, cancel: Bool = true) {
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
        let epoch = UUID()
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
            await EngineCarriedHabits.record(on: row, dataRoot: root)
        })
        messageObservers.append(center.addObserver(for: TurnTracePersistLane.DispatchClosed.self) { message in
            await EngineCarriedHabits.record(on: message.row, dataRoot: root)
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
        MacPersonInput.startPresenceWakes()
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
        AbilityStore(dataRoot: dataRoot).signal(up ? "network.up" : "network.down", ["is_up": .bool(up)])
        post(Happening(.world, subject: "mac:network", door: "mac",
            words: up ? "The Mac's network is up." : "The Mac's network is down.",
            once: "mac:network:\(up):" + String(at.timeIntervalSince1970)), dataRoot: dataRoot)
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
        intentionRead.write { intentionFiles = [] }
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

    private func signalled(_ signal: String, only: String? = nil, except: String? = nil,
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
        let indexed = Self.indexedSignal(signal, dataRoot: dataRoot)
        let fileNews = signal.hasPrefix("file.changed:") && payload["changed"] != nil
        var identity = fileNews ? payload.filter { !["path", "changed", "changed_more", "skipped_symbolic_links"].contains($0.key) } : payload
        let jointSignal = AbilityStore.bodyJointSignals.contains(signal)
        if jointSignal { identity["generation"] = nil }
        let news = (fileNews ? indexed : signal) + ((try? JSONValue.object(identity).serialize(pretty: false)) ?? "")
        guard let index else {
            if ["held", "resumed"].contains(signal) { heldBack[(only ?? "") + "\u{0}" + news] = (signal, only, payload, origin, delivery) }
            return nil
        }
        let parts = (index[indexed] ?? []).filter { (only == nil || $0.id == only) && $0.id != except }
        guard !parts.isEmpty else { return nil }
        var handed: Task<Void, Never>?
        var input = payload
        input["signal"] = .string(signal)
        input["at"] = .string(ISO8601DateFormatter().string(from: Date()))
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
                            guard try await store.claimScheduledWake(part: current.id, clock: scheduled.clock, through: scheduled.through) else { return }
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

    private static func watchedURL(_ signal: String, dataRoot: URL) -> URL {
        ExistingCornersSourceProvider.watchPath(String(signal.dropFirst("file.changed:".count)), dataRoot: dataRoot)
    }
    private static func indexedSignal(_ signal: String, dataRoot: URL) -> String {
        signal.hasPrefix("file.changed:") ? "file.changed:" + watchedURL(signal, dataRoot: dataRoot).path : signal
    }

    @discardableResult
    private func refreshIntentions(dataRoot: URL, epoch: UUID) async -> Result<Set<String>, Error> {
        await intentionRead.read({ () -> Result<Set<String>, Error> in
            do {
                let state = try await DeskStore(dataRoot: dataRoot).liveState()
                let now = Date()
                var files = Set<String>()
                for entry in MyQueue.entries(state) {
                    guard let name = MyQueue.fileWatchSignal(entry.step, at: now) else { continue }
                    files.insert(Self.indexedSignal(name, dataRoot: dataRoot))
                }
                return .success(files)
            } catch { return .failure(error) }
        }, publish: { result in
            guard lifecycle == epoch, !Task.isCancelled else { return }
            switch result {
            case .success(let files): intentionFiles = files
            case .failure(let error):
                intentionFiles = []
                nativeLog("[wake] intention file watches stopped: Desk does not read (%@)", error.localizedDescription)
            }
            updateFileWatches(dataRoot: dataRoot)
        })
    }

    @discardableResult
    private func refresh(dataRoot: URL, epoch: UUID) async -> String? {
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
            let failure = error as? ToolFailureError ?? AbilityStore(dataRoot: dataRoot).repairFailure(
                source: dataRoot.appendingPathComponent("abilities"), detail: error.localizedDescription)
            RepairOwed.owe(dataRoot, id: "parts-index:" + UUID().uuidString.lowercased(), kind: .run,
                operation: "parts.index", owner: failure.owner ?? dataRoot.appendingPathComponent("abilities").path,
                words: """
                    Part wakes stopped because the catalog did not read: \(error.localizedDescription). Preserve the named source before repairing it; old \
                    wake wiring is not current authority.
                    """,
                nextCall: failure.nextCall)
            nativeLog("[wake] part wakes stopped: abilities do not read (%@)", error.localizedDescription)
            return failure.localizedDescription
        }
        var built: [String: [AbilityStore.File]] = [:]
        for file in files {
            var signals = Set(file.wakes.map { Self.indexedSignal($0, dataRoot: dataRoot) })
            if signals.remove("body.changed") != nil { signals.formUnion(AbilityStore.bodyJointSignals) }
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
        RepairOwed.settle(dataRoot, operation: "parts.index", evidence: .init(source: "abilities", id: "index-rebuilt:" + UUID().uuidString.lowercased()))
        return nil
    }

    enum FileWatchDeclaration: Sendable { case queue, part(String) }

    static func withFileWatches<T>(_ signals: [String], dataRoot: URL, declaration: FileWatchDeclaration,
        isolation: isolated (any Actor)? = #isolation, isDeclared: (T) -> Bool = { _ in true },
        commit: () async throws -> T) async throws -> (T, Result<[JSONValue], SenseFailure>) {
        let paths = Set(signals.filter { $0.hasPrefix("file.changed:") }.map { indexedSignal($0, dataRoot: dataRoot) }).sorted()
        guard !paths.isEmpty else { return (try await commit(), .success([])) }
        let reserved = try await shared.reserveFileWatches(paths, dataRoot: dataRoot)
        let result: Result<T, Error>
        var attempted = false
        var confirm = false
        do {
            try await shared.waitForFileWatches(reserved)
            try Task.checkCancellation()
            attempted = true
            let committed = try await commit()
            confirm = isDeclared(committed)
            result = .success(committed)
        } catch { result = .failure(error) }
        let watches = await settle { [attempted, confirm] in
            await shared.releaseFileWatches(reserved, dataRoot: dataRoot, declaration: attempted ? declaration : nil, confirm: confirm)
        }
        return (try result.get(), watches)
    }

    static func fileWatchReceipt(_ watches: Result<[JSONValue], SenseFailure>, in receipt: [String: JSONValue]) -> [String: JSONValue] {
        switch watches {
        case .success(let readings):
            guard !readings.isEmpty else { return receipt }
            return receipt.merging(["file_watches": .array(readings)]) { $1 }
        case .failure(let failure):
            return failure.failureEvidence().merging(["effects": receipt["effects"] == .string("none") ? .string("none") : .string("partial"),
                "detail": .string(failure.message + " See the saved declaration in the result."),
                "result": .object(receipt)]) { $1 }
        }
    }

    private func reserveFileWatches(_ signals: [String], dataRoot: URL) throws -> [String: ScopedWaiter] {
        guard let epoch = lifecycle else {
            throw SenseSourceChange.fileWatchRefusal(at: Self.watchedURL(signals[0], dataRoot: dataRoot).path,
                cause: SenseFailure(code: "source_unavailable", message: "The file watch service is stopped."))
        }
        var reserved: [String: ScopedWaiter] = [:]
        for signal in signals {
            if watches[signal] == nil { startFileWatch(signal, dataRoot: dataRoot, epoch: epoch) }
            watches[signal]?.reservations += 1
            reserved[signal] = watches[signal]?.ready
        }
        return reserved
    }

    private func waitForFileWatches(_ reserved: [String: ScopedWaiter]) async throws {
        let ordered = reserved.sorted { $0.key < $1.key }
        for (signal, ready) in ordered {
            await ready.park()
            try Task.checkCancellation()
            _ = try fileWatchReading(signal, ready)
        }
        for (signal, ready) in ordered { _ = try fileWatchReading(signal, ready) }
    }

    private func fileWatchReading(_ signal: String, _ ready: ScopedWaiter) throws(SenseFailure) -> JSONValue {
        let path = String(signal.dropFirst("file.changed:".count))
        guard let watch = watches[signal], watch.ready === ready, let reading = watch.reading else {
            throw SenseSourceChange.fileWatchRefusal(at: path, cause: .init(code: "source_unavailable", message: "The file observation ended."))
        }
        switch reading {
        case .success(let reading):
            guard !watch.ended, reading.events.isArmed else {
                let detail = reading.events.armingFailure?.localizedDescription ?? "The file observation ended."
                throw SenseSourceChange.fileWatchRefusal(at: path, cause: .init(code: "source_unavailable", message: detail))
            }
            return reading.evidence
        case .failure(let cause): throw SenseSourceChange.fileWatchRefusal(at: path, cause: cause)
        }
    }

    private func releaseFileWatches(_ reserved: [String: ScopedWaiter], dataRoot: URL, declaration: FileWatchDeclaration?,
                                    confirm: Bool) async -> Result<[JSONValue], SenseFailure> {
        var refreshFailure: String?
        if let declaration, let epoch = lifecycle, reserved.contains(where: { watches[$0.key]?.ready === $0.value }) {
            switch declaration {
            case .queue:
                if case .failure(let error) = await refreshIntentions(dataRoot: dataRoot, epoch: epoch) {
                    refreshFailure = "The Desk could not be read. " + error.localizedDescription
                }
            case .part:
                refreshFailure = await refresh(dataRoot: dataRoot, epoch: epoch)
            }
        }
        let wanted = wantedFileWatches
        defer {
            for (signal, ready) in reserved {
                guard var watch = watches[signal], watch.ready === ready, watch.reservations > 0 else { continue }
                watch.reservations -= 1
                if watch.reservations == 0, watch.ended || !wanted.contains(signal) {
                    retireWatch(watches.removeValue(forKey: signal)?.task)
                } else {
                    watches[signal] = watch
                }
            }
        }
        guard confirm, let declaration else { return .success([]) }
        var readings: [JSONValue] = []
        for (signal, ready) in reserved.sorted(by: { $0.key < $1.key }) {
            let adopted = switch declaration {
            case .queue: intentionFiles.contains(signal)
            case .part(let id): index?[signal]?.contains(where: { $0.id == id }) == true
            }
            guard lifecycle != nil, refreshFailure == nil, adopted else {
                let detail = refreshFailure ?? "The saved declaration has no active subscription."
                return .failure(SenseSourceChange.fileWatchRefusal(at: String(signal.dropFirst("file.changed:".count)),
                    cause: .init(code: "source_unavailable", message: detail)))
            }
            do throws(SenseFailure) { readings.append(try fileWatchReading(signal, ready)) }
            catch { return .failure(error) }
        }
        return .success(readings)
    }

    private var wantedFileWatches: Set<String> {
        Set((index ?? [:]).keys.filter { $0.hasPrefix("file.changed:") }).union(intentionFiles)
    }

    private func updateFileWatches(dataRoot: URL) {
        guard let epoch = lifecycle else { return }
        let wanted = wantedFileWatches
        unavailableFileWatches.formIntersection(wanted)
        for signal in Set(watches.keys).subtracting(wanted) where watches[signal]?.reservations == 0 {
            retireWatch(watches.removeValue(forKey: signal)?.task)
        }
        for signal in wanted {
            if watches[signal] == nil { startFileWatch(signal, dataRoot: dataRoot, epoch: epoch) }
            watches[signal]?.activate.resume()
        }
    }

    private func startFileWatch(_ signal: String, dataRoot: URL, epoch: UUID) {
        let file = String(signal.dropFirst("file.changed:".count))
        let ready = ScopedWaiter()
        let activate = ScopedWaiter()
        let task = Task {
            defer {
                if watches[signal]?.ready === ready {
                    if watches[signal]?.reservations == 0 { watches.removeValue(forKey: signal) }
                    else { watches[signal]?.ended = true }
                }
                ready.resume()
            }
            func reading(_ result: Result<(evidence: JSONValue, events: FileChangeEvents), SenseFailure>) -> Bool {
                guard lifecycle == epoch, !Task.isCancelled, watches[signal]?.ready === ready else { return false }
                watches[signal]?.reading = result
                ready.resume()
                return true
            }
            var last: [String: [Int64]]?
            var lastSkippedLinks = 0
            func unavailable(_ failure: SenseFailure) async {
                guard reading(.failure(failure)), wantedFileWatches.contains(signal) else { return }
                unavailableFileWatches.insert(signal)
                let detail = "File watch unavailable: " + failure.message
                nativeLog("[wake] %@ %@", signal, detail)
                await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                    address: signal, summary: detail, at: Date(), observationID: file))
            }
            func news(_ now: [String: [Int64]], available: Bool, edge: FileChangeEvents.Change?, skippedLinks: Int = 0) async {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                let paths = last.map { before in
                    Set(before.keys).union(now.keys).filter { before[$0] != now[$0] }.sorted()
                } ?? []
                let observed = edge?.observation?.generation
                let transient = last != nil && observed?.isDirectory != true
                    && (edge?.mixed == true || (now.isEmpty && observed?.exists == true))
                guard !paths.isEmpty || available || transient else { return }
                let changed: [JSONValue] = paths.prefix(50).map { path in
                    let change = last?[path] == nil ? "added" : now[path] == nil ? "removed" : "edited"
                    return .object(["path": .string(path), "change": .string(change)])
                }
                var payload: [String: JSONValue] = ["path": .string(paths.count == 1 ? paths[0] : file), "changed": .array(changed)]
                if skippedLinks > 0 { payload["skipped_symbolic_links"] = .int(Int64(skippedLinks)) }
                if available { payload["available"] = .bool(true) }
                if paths.count > 50 { payload["changed_more"] = .int(Int64(paths.count - 50)) }
                await self.signalled(signal, payload, dataRoot: dataRoot, epoch: epoch, fileEdge: edge)
            }
            let corner = SenseCorner.fileKind(URL(fileURLWithPath: file).pathExtension.lowercased())
            let repairs = EventDeadlinePhysiology.storeAndFileEvents(paths: [], notifications: [SensesHub.DidBecomeReady.name])
            var repairEdges = repairs.makeAsyncIterator()
            while !Task.isCancelled {
                do {
                    try await SensesHub.shared.waitUntilReady()
                    break
                } catch is CancellationError { return }
                catch {
                    guard self.lifecycle == epoch, !Task.isCancelled else { return }
                    await unavailable(SenseFailure(error, code: "source_unavailable"))
                    guard wantedFileWatches.contains(signal), await repairEdges.next() != nil else { return }
                }
            }
            do {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                guard let provider = SensesHub.shared.source as? any SenseSourceWatchingProvider else {
                    throw SenseFailure(code: "source_unavailable", message: "The senses' file source is not installed.")
                }
                let stream = try await provider.changes(for: corner, address: file, operation: .init(turn: nil, passive: true))
                for await change in stream {
                    guard self.lifecycle == epoch, !Task.isCancelled else { return }
                    switch change {
                    case .changed(_, let observed, let edge):
                        guard let observed else {
                            await unavailable(SenseFailure(code: "source_unavailable", message: "The file source supplied no checked membership identity."))
                            continue
                        }
                        let skippedLinks = observed.skippedLinks
                        let note = "Skipped symbolic links while watching the folder (\(skippedLinks) total)."
                        var evidence: [String: JSONValue] = ["path": .string(file), "status": .string("watching"),
                            "skipped_symbolic_links": .int(Int64(skippedLinks))]
                        if skippedLinks > 0 { evidence["detail"] = .string(note) }
                        guard reading(.success((.object(evidence), observed.events))) else { return }
                        if last == nil { await activate.park() }
                        guard self.lifecycle == epoch, !Task.isCancelled else { return }
                        let available = unavailableFileWatches.remove(signal) != nil
                        if available {
                            await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                                address: signal, summary: "File watch available again.", at: Date(), observationID: file))
                        }
                        if skippedLinks > 0, skippedLinks != lastSkippedLinks {
                            await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                                address: signal, summary: note, at: Date(), observationID: file))
                        }
                        await news(observed.files, available: available, edge: edge, skippedLinks: skippedLinks)
                        last = observed.files
                        lastSkippedLinks = skippedLinks
                    case .absent(let edge, let events):
                        let evidence: JSONValue = .object(["path": .string(file), "status": .string("waiting_for_path")])
                        guard reading(.success((evidence, events))) else { return }
                        if last == nil { await activate.park() }
                        guard self.lifecycle == epoch, !Task.isCancelled else { return }
                        let available = unavailableFileWatches.remove(signal) != nil
                        if available {
                            await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                                address: signal, summary: "File watch available again; watched path is absent.", at: Date(), observationID: file))
                        }
                        await news([:], available: available, edge: edge)
                        last = [:]
                        lastSkippedLinks = 0
                    case .unavailable(let failure):
                        await unavailable(failure)
                    }
                }
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                if case .failure? = watches[signal]?.reading { return }
                await unavailable(SenseFailure(code: "source_unavailable",
                    message: "Source observation ended; a part/catalog change registers the source again."))
            } catch {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                await unavailable(SenseFailure(code: "source_unavailable", message: error.localizedDescription))
            }
        }
        watches[signal] = FileWatch(task: task, ready: ready, activate: activate)
    }
}
