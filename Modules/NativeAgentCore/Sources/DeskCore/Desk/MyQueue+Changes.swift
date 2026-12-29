import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `MyQueue+Changes.swift` | Commit queue capture, release, updates and closure |

extension MyQueue {

    public static func signalMatches(_ signal: String, pattern: String, dataRoot: URL) -> Bool {
        let prefix = "file.changed:"
        if pattern.hasPrefix(prefix), signal.hasPrefix(prefix) {
            let path = NativeAgentWorkspaceRoot.resolveFileEntryPath(String(pattern.dropFirst(prefix.count)), dataRoot: dataRoot).path
            let arrived = NativeAgentWorkspaceRoot.resolveFileEntryPath(String(signal.dropFirst(prefix.count)), dataRoot: dataRoot).path
            return arrived == path || arrived.hasPrefix(path == "/" ? path : path + "/")
        }
        return signal == pattern || signal.hasPrefix(pattern + ":")
    }

    package static func readSignals(_ item: DeskItem, at now: Date) -> [String] {
        guard let round = item.round, !round.reads.isEmpty, carries(item), item.nextMove == .event(.change),
              item.step?.ends.endsAt.map({ now >= $0 }) != true else { return [] }
        return round.reads.compactMap { thing in
            if let session = thing.session { return "session.changed:" + session }
            guard thing.name.hasPrefix("/"), !thing.isScratch, thing.revision != nil else { return nil }
            return "file.changed:" + thing.name
        }
    }

    private static func deskTarget(_ signal: String) -> String? {
        let prefix = "desk.changed:"
        return signal.hasPrefix(prefix) ? String(signal.dropFirst(prefix.count)) : nil
    }

    package static func deskWatchTargets(_ item: DeskItem, at now: Date) -> [String] {
        guard let entry = entry(item), entry.step.watch != nil else { return [] }
        return signals(entry.step, at: now).compactMap(deskTarget)
    }

    private static func upstream(of signal: String, in state: DeskState, at now: Date) -> Set<String> {
        guard let source = deskTarget(signal) else { return [] }
        let items = Dictionary(state.items.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
        var pending = [source], seen = Set<String>()
        while let handle = pending.popLast() {
            guard seen.insert(handle).inserted, let item = items[handle] else { continue }
            pending += deskWatchTargets(item, at: now)
        }
        return seen
    }

    public static func releaseSignal(
        _ signal: String, summary: String, peers: [String] = [], watchOnly: Bool = false, readsOnly: Bool = false,
        elevated: [String] = [], access: ICloudChatFileAccessPolicy.Ceiling? = nil,
        canReleaseTainted: @Sendable (DeskStep) -> Bool = { $0.action == nil && $0.say == nil },
        store: DeskStore, at now: Date
    ) async throws -> Bool {
        guard !signal.hasPrefix("schedule:"), !["held", "resumed"].contains(signal) else { return false }
        @Sendable func waiting(in state: DeskState) -> [DeskItem] {
            let sources = upstream(of: signal, in: state, at: now)
            return state.items.filter { item in
                guard !sources.contains(item.handle) else { return false }
                if readSignals(item, at: now).contains(signal) { return true }
                guard !readsOnly, let entry = MyQueue.entry(item) ?? MyQueue.causalEntry(item) else { return false }
                if let wait = entry.step.causalWait, !watchOnly || entry.step.watch != nil, !item.waitsOnParty, !isOver(entry, at: now) {
                    return wait.trigger.signals.contains { watchOnly ? signal == $0 : signalMatches(signal, pattern: $0, dataRoot: store.dataRoot) }
                }
                switch item.nextMove.when {
                case .signal?, .every?: break
                default: return false
                }
                let patterns = signals(entry.step, at: now)
                if watchOnly { return entry.step.watch != nil && patterns.contains(signal) }
                return patterns.contains { signalMatches(signal, pattern: $0, dataRoot: store.dataRoot) }
            }
        }
        guard try await !waiting(in: store.now).isEmpty else { return false }
        return try await DurableFiles.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let untrusted = peers.filter { !CapabilityLifecycle.ownerTrusts(store.dataRoot, $0) }
            let safeSummary = untrusted.isEmpty ? summary : ""
            var ops: [DeskOp] = []
            for item in try await waiting(in: store.now) {
                let read = readSignals(item, at: now).contains(signal), question = item.step?.question != nil
                let condition: When
                if read {
                    condition = .signal(signal)
                    if signal.hasPrefix("file.changed:") {
                        let path = String(signal.dropFirst("file.changed:".count))
                        guard let before = item.round?.reads.first(where: { $0.name == path }),
                              let after = try? DeskThing.standing(path, in: store.dataRoot),
                              after.absent || after.revision != nil && before.revision != after.revision else { continue }
                    }
                } else if let pattern = item.step?.causalWait?.trigger.signals.first(where: { signalMatches(signal, pattern: $0, dataRoot: store.dataRoot) }) {
                    condition = .signal(pattern)
                } else if let filed = item.nextMove.when { condition = question ? .signal(signal) : filed }
                else { continue }
                if !untrusted.isEmpty || !elevated.isEmpty || access?.modes.isEmpty == false {
                    var updated = item.step ?? DeskStep(words: "", when: When.ownTurn.stored, origin: "self")
                    guard canReleaseTainted(updated) else { continue }
                    updated.narrow(peers: untrusted, elevated: elevated, access: access)
                    if updated != item.step {
                        if item.step == nil { updated.lifeID = try DataRootLife.current(in: store.dataRoot) }
                        ops.append(DeskOp(handle: item.handle, body: .addRef(ref: DeskRef(kind: .step(updated)))))
                    }
                }
                let detail = question || safeSummary.isEmpty ? "" : " " + safeSummary
                let text = read ? "Something I read changed." : "Released: " + signal + detail
                ops.append(DeskOp(handle: item.handle,
                    body: .appendNote(text: text, author: "system", releaseCondition: condition.stored)))
            }
            guard !ops.isEmpty else { return false }
            try await store.commitUnlocked(ops, feed: feed)
            return true
        }
    }

    package static func releaseRecord(_ id: String) -> String { "Record: " + id + "." }

    package static func releaseNews(
        _ expected: Entry, topic: String, quote: String, door: String, record: String, peers: [String], elevated: [String],
        access: ICloudChatFileAccessPolicy.Ceiling?,
        canReleaseTainted: @Sendable (DeskStep) -> Bool, store: DeskStore, at now: Date
    ) async throws -> Bool {
        try await DurableFiles.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let state = try await store.now
            let cited = releaseRecord(record)
            guard let item = state.items.first(where: { $0.handle == expected.item.handle }), let entry = Self.entry(item) ?? Self.causalEntry(item),
                  entry.step.when == expected.step.when, entry.step.filedAt == expected.step.filedAt,
                  entry.step.causalWait == expected.step.causalWait, entry.step.canRun, !isOver(entry, at: now),
                  entry.item.nextMove.when == .news(topic) || entry.step.causalWait?.trigger.topics.contains(topic) == true,
                  !item.notes.contains(where: { $0.author == "system" && $0.text.hasSuffix(cited) }) else { return false }
            let untrusted = { (sources: [String]) in sources.filter { !CapabilityLifecycle.ownerTrusts(store.dataRoot, $0) } }
            let written = untrusted(peers), steering = untrusted(elevated)
            var updated = entry.step
            updated.narrow(peers: written, elevated: steering, access: access)
            let tainted = !written.isEmpty || !steering.isEmpty || access?.modes.isEmpty == false
            guard !tainted || canReleaseTainted(entry.step) else { return false }
            var ops: [DeskOp] = []
            if updated != entry.step {
                ops.append(DeskOp(handle: item.handle, body: .addRef(ref: DeskRef(kind: .step(updated)))))
            }
            ops.append(DeskOp(handle: item.handle,
                body: .appendNote(text: "Released: news: " + (tainted ? "" : quote + " ") + "(" + door + ") " + cited, author: "system",
                                  releaseCondition: When.news(topic).stored)))
            try await store.commitUnlocked(ops, feed: feed)
            return true
        }
    }

    public enum Change: String, Sendable { case added, reused, updated }

    public struct Filing: Sendable {
        public let entry: Entry
        public let change: Change
        package let move: DeskNextMove
        let choice: (previous: DeskChoice?, saved: DeskChoice?)?
        package private(set) var makeMarkFailure: String?

        init(_ entry: Entry, _ change: Change, in state: DeskState, root: URL, previous: DeskChoice? = nil) {
            self.entry = entry
            self.change = change
            move = state.move(for: entry.item, dataRoot: root)
            let saved = entry.step.best
            choice = change != .reused && saved != previous ? (previous, saved) : nil
        }

        func markingChoice(in root: URL) -> Self {
            guard let choice else { return self }
            let oldRef: String? = if case .made(let ref, _)? = choice.previous { ref } else { nil }
            let newRef: String? = if case .made(let ref, _)? = choice.saved { ref } else { nil }
            guard oldRef != nil || newRef != nil else { return self }
            let studio = MakeStudio(dataRoot: root)
            do {
                try CredentialFileLock.withLock(studio.root) {
                    if case .made(let ref, let version)? = choice.saved {
                        guard try studio.readMeta(ref)?.made(version) != nil else {
                            throw PersistenceCoreError.ioFailure("\(ref) no longer has version \(version).")
                        }
                        try studio.choose(ref, version)
                    }
                    if case .made(let ref, let version)? = choice.previous, ref != newRef, try studio.readMeta(ref)?.chosen == version {
                        try studio.choose(ref, nil)
                    }
                }
                return self
            } catch {
                nativeLog("The version chosen for a piece in Make was not marked on it: %@", error.localizedDescription)
                var result = self
                result.makeMarkFailure = "The step was saved, but Make could not finish marking the choice: "
                    + NativeAppSecretRedactor.redactText(error.localizedDescription)
                return result
            }
        }
    }

    public struct PromiseFiling: Sendable {
        public let target: String?
        public let step: DeskStep
        let expectedUpdatedAt: String?
        let directed: Date?
        public init(target: String?, expectedUpdatedAt: String?, directed: Date?, step: DeskStep) {
            self.target = target
            self.expectedUpdatedAt = expectedUpdatedAt
            self.directed = directed
            self.step = step
        }
    }

    public struct PromiseLanding: Sendable {
        public let id: String
        public let change: Change
        public var leftStopped = false
    }

    public static func capture(_ filings: [PromiseFiling], store: DeskStore) async throws
        -> [Result<PromiseLanding, Error>] {
        try await DurableFiles.withFileLock(store.opsPath) {
            let current = try await store.liveState().items.filter(carries)
            var results: [Result<PromiseLanding, Error>] = []
            for filing in filings {
                guard !Task.isCancelled else { break }
                do {
                    var landing: PromiseLanding
                    if let target = filing.target {
                        guard let item = current.first(where: { $0.handle == target }),
                              item.updatedAt == filing.expectedUpdatedAt else { throw Superseded() }
                        let existing = entry(item)
                        var step = filing.step
                        let addition: String? = item.step.flatMap { previous in
                            previous.words.trimmedNonEmpty == nil || previous.words == filing.step.words || item.notes.contains(where: { $0.text == filing.step.words })
                                ? nil : filing.step.words
                        }
                        if let previous = item.step {
                            step = previous
                            if previous.words.trimmedNonEmpty == nil { step.words = filing.step.words }
                            if filing.step.prove {
                                step.prove = true
                                step.proofOf = filing.step.proofOf
                            } else {
                                step.when = filing.step.when
                                step.rhythm = filing.step.rhythm
                                step.sourceTime = filing.step.sourceTime
                                step.card = filing.step.card
                            }
                            step.evidence = filing.step.evidence
                            step.promiseCaptures = filing.step.promiseCaptures
                            step.aim = previous.aim?.merging(filing.step.aim) ?? filing.step.aim
                            step.best = previous.best ?? filing.step.best
                            step.narrow(peers: filing.step.peers, elevated: filing.step.elevated, access: filing.step.fileAccessCeiling)
                            if existing == nil {
                                step.preserveOrigin(of: previous)
                                step.origin = filing.step.origin
                                step.session = filing.step.session
                                step.replyRoute = filing.step.replyRoute
                            }
                        }
                        if !filing.step.prove { step.declaredWait = filing.step.declaredWait }
                        let echo = item.hasHeard(step, saidIn: filing.step.turn)
                        let handingBack = !echo && filing.step.aim != nil && item.handsBack(directed: filing.directed)
                        step.filedAt = filing.step.filedAt
                        if filing.step.filedAt != nil { step.filedRow = filing.step.filedRow }
                        if let entry = existing {
                            let updated = try await store.addQueueStep(step, replacing: entry, capturing: true, addition: addition,
                                handingBack: handingBack, echo: echo)
                            landing = PromiseLanding(id: updated.entry.name, change: updated.change)
                        } else {
                            try await store.attachCapturedStepUnlocked(step, to: item, addition: addition, handingBack: handingBack, echo: echo)
                            landing = PromiseLanding(id: "desk." + item.alias, change: .updated)
                        }
                        landing.leftStopped = filing.step.aim != nil && item.isStopped && !handingBack
                    } else {
                        let queued = try await store.addQueueStep(filing.step, matchingWords: false, capturing: true)
                        landing = PromiseLanding(id: queued.entry.name, change: queued.change)
                    }
                    results.append(.success(landing))
                } catch is CancellationError {
                    break
                } catch { results.append(.failure(error)) }
            }
            return results
        }
    }

    public static func add(_ step: DeskStep, blockedOn: [String] = [], store: DeskStore) async throws -> Filing {
        try await store.addQueueStep(step, blockedOn: blockedOn)
    }

    package static func addResume(_ step: DeskStep, run: String, store: DeskStore) async throws {
        _ = try await store.addQueueStep(step, resumeRun: run)
    }

    public static func update(_ entry: Entry, step: DeskStep, store: DeskStore) async throws -> Filing {
        try await store.addQueueStep(step, replacing: entry)
    }

    public struct Superseded: Error, LocalizedError, Sendable {
        public init() {}
        public var errorDescription: String? { "The queued step changed or closed before settlement; the newer state was kept." }
    }

    public enum Closure: Sendable, Equatable { case requested, finishedHabit }

    @discardableResult
    public static func finish(_ entry: Entry, dropped: Bool, why: String, store: DeskStore,
                              sources: [String] = []) async throws -> Closure {
        let result = try await finishCommitted(entry, dropped: dropped, why: why, store: store, sources: sources)
        try result.settlement.get()
        return result.closure
    }

    static func settleDelivered(_ entry: Entry, why: String, store: DeskStore) async throws {
        let result = try await finishCommitted(entry, dropped: false, why: why, store: store, sources: [], settling: true)
        try result.settlement.get()
    }

    package static func finishCommitted(_ entry: Entry, dropped: Bool, why: String, store: DeskStore, sources: [String], settling: Bool = false)
        async throws -> (closure: Closure, op: DeskOp, settlement: Result<Void, any Error>) {
        try await DurableFiles.withFileLock(store.opsPath) {
            guard let current = try await Self.entry(entry.item.handle, store: store),
                  current.item.updatedAt == entry.item.updatedAt else { throw Superseded() }
            guard let result = try await store.finishItem(current.item.handle, expectedUpdatedAt: current.item.updatedAt,
                outcomeSummary: why, canceled: dropped, sources: sources, settling: settling) else { throw Superseded() }
            return (result.finishedHabit ? .finishedHabit : .requested, result.op, result.settlement)
        }
    }

    private static func carriedSettlements(for entry: Entry, store: DeskStore) async throws -> [MyQueueCarried.Settlement] {
        try await MyQueueCarried.owedSettlements(dataRoot: store.dataRoot).filter {
            $0.item.objectValue?["handle"] == .string(entry.item.handle)
        }
    }

    package static func canOfferCardHandoff(_ entry: Entry, store: DeskStore) async throws -> Bool {
        try await DurableFiles.withFileLock(store.opsPath) {
            guard let current = try await Self.entry(entry.item.handle, store: store),
                  current.item.updatedAt == entry.item.updatedAt else { throw Superseded() }
            return try await carriedSettlements(for: current, store: store).isEmpty
        }
    }

    package static func acknowledgeCardHandoff(_ entries: [Entry], dataRoot: URL) async {
        guard !entries.isEmpty else { return }
        await settle {
            let store = DeskStore(dataRoot: dataRoot)
            for entry in entries {
                do { try await settleDelivered(entry, why: "Taken by the card's continued turn.", store: store) }
                catch is Superseded { continue }
                catch {
                    nativeLog("[queue] %@ was taken by its card's turn but could not be closed; it stays open on the queue: %@", entry.item.handle,
                              error.localizedDescription)
                }
            }
        }
    }

    static func finish(
        _ requested: [DeskOp], items: [DeskItem], feed: DeskFeed, store: DeskStore
    ) async throws -> (ops: [DeskOp], finishedHabit: Bool, settlement: Result<Void, any Error>) {
        let handles = Set(items.compactMap { entry($0)?.item.handle })
        let debts = handles.isEmpty ? [] : try await MyQueueCarried.owedSettlements(dataRoot: store.dataRoot).filter {
            guard let handle = $0.item.objectValue?["handle"]?.stringValue, !handle.isEmpty else {
                throw PersistenceCoreError.ioFailure("The intention's settlement snapshot is unreadable.")
            }
            return handles.contains(handle)
        }
        var endings: [String: String] = [:]
        if !debts.isEmpty {
            let savedEntries = try debts.map { try $0.savedEntry() }
            let state = try await store.liveState()
            for (debt, saved) in zip(debts, savedEntries) {
                let handle = saved.item.handle
                try await store.recordCarriedNotes(debt.notes, for: saved.item, once: debt.fingerprint)
                if endings[handle] == nil {
                    endings[handle] = debt.ending(for: saved, current: state.items.first { $0.handle == handle }.flatMap(entry))
                }
            }
        }
        let ops = requested.map { op in
            guard let reason = endings[op.handle] else { return op }
            var op = op
            op.body = .closeItem(outcomeSummary: reason, status: .done)
            return op
        }
        let latest = debts.isEmpty ? feed : try await store.readFeedUnlocked()
        let checkpointEntry = items.lazy.compactMap { entry($0) }.first { resumeRun(findingKey: $0.item.findingKey) != nil }
        let run = resumeRun(findingKey: checkpointEntry?.item.findingKey)
        let checkpointClose = checkpointEntry.flatMap { entry in ops.first { $0.handle == entry.item.handle } }
        let dropped = if case .closeItem(_, .canceled)? = checkpointClose?.body { true } else { false }
        let abandonment = try (dropped ? run : nil).map { try PartRunStore.ClaimOwnership($0, root: store.dataRoot) }
        let committed = try await store.commitUnlocked(ops, feed: latest).ops
        guard run != nil || !debts.isEmpty else { return (committed, !endings.isEmpty, .success(())) }
        let settlement: Result<Void, any Error> = await settle {
            var cleanupFailure: RunCleanupFailure?
            if let entry = checkpointEntry, let run {
                do {
                    if let abandonment { try abandonment.abandon() }
                    else { try PartRunStore.discard(run, root: store.dataRoot) }
                } catch {
                    cleanupFailure = RunCleanupFailure(entry: entry, dropped: dropped, runID: run, underlying: error)
                }
            }
            do { try await MyQueueCarried.markFinished(debts, keepProof: true, dataRoot: store.dataRoot) }
            catch {
                if let cleanupFailure { return .failure(cleanupFailure) }
                return .failure(ToolFailureError("The close committed, but MY QUEUE could not finish settlement: \(error.localizedDescription)",
                    effects: .occurred, owner: "MY QUEUE", instruction: "Read the Desk to reconcile the recorded ending."))
            }
            if let cleanupFailure { return .failure(cleanupFailure) }
            return .success(())
        }
        return (committed, !endings.isEmpty, settlement)
    }

    public struct RunCleanupFailure: Error, LocalizedError, Sendable {
        public let entry: Entry
        public let dropped: Bool
        public let runID: String
        public let underlying: any Error
        public var errorDescription: String? { underlying.localizedDescription }
    }

    package static func releaseFinishedRun(findingKey: String?, dropped: Bool, store: DeskStore) throws {
        if let run = resumeRun(findingKey: findingKey) {
            if dropped { try abandonDroppedRun(run, store: store) }
            else { try PartRunStore.discard(run, root: store.dataRoot) }
        }
    }

    @discardableResult
    package static func abandonDroppedRun(_ run: String, store: DeskStore) throws -> Bool {
        try PartRunStore.ClaimOwnership(run, root: store.dataRoot).abandon()
    }

    package static func settleResumeStep(_ run: String, waitingWords: String?, store: DeskStore) async throws {
        let state = try await store.liveState()
        for entry in entries(state) where resumeRun(findingKey: entry.item.findingKey) == run {
            if let waitingWords {
                guard entry.step.words != waitingWords else { continue }
                var step = entry.step
                step.words = waitingWords
                _ = try await update(entry, step: step, store: store)
            } else if !entry.item.takesRounds {
                try await finish(entry, dropped: false, why: "resumed", store: store)
            }
        }
    }

    package static func resumeRun(findingKey: String?) -> String? {
        guard let findingKey, findingKey.range(of: #"^ability\.resume:run-[0-9a-f]{8}$"#, options: .regularExpression) != nil else { return nil }
        return String(findingKey.dropFirst("ability.resume:".count))
    }

    public static func skillRunWords(skill: String, run: String, question: String, held: [String]) -> String {
        "Resume \(skill) run \(run): \(question) (held by run \(run)"
            + (held.isEmpty ? "" : ": " + held.joined(separator: ", ")) + ")"
    }

    public static func entry(_ handle: String, store: DeskStore) async throws -> Entry? {
        try await store.liveState().items.first { $0.handle == handle }.flatMap(entry)
    }
}
