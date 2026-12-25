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

    public static func releaseSignal(
        _ signal: String, summary: String, peers: [String] = [], watchOnly: Bool = false,
        canReleaseTainted: @Sendable (DeskStep) -> Bool = { $0.action == nil && $0.say == nil },
        store: DeskStore, at now: Date
    ) async throws -> Bool {
        guard !signal.hasPrefix("schedule:"), !["held", "resumed"].contains(signal) else { return false }
        @Sendable func waiting(in state: DeskState) -> [Entry] {
            entries(state).filter { entry in
                guard case .signal(let pattern)? = entry.item.nextMove.when else { return false }
                if watchOnly && (entry.step.watch == nil || pattern != signal) { return false }
                return entry.step.canRun && !isOver(entry, at: now)
                    && signalMatches(signal, pattern: pattern, dataRoot: store.dataRoot)
            }
        }
        guard try await !waiting(in: store.now).isEmpty else { return false }
        return try await DurableFiles.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let untrusted = peers.filter { !CapabilityLifecycle.ownerTrusts(store.dataRoot, $0) }
            let safeSummary = untrusted.isEmpty ? summary : ""
            var ops: [DeskOp] = []
            for entry in try await waiting(in: store.now) {
                guard case .signal(let pattern)? = entry.item.nextMove.when else { continue }
                if !untrusted.isEmpty {
                    guard canReleaseTainted(entry.step) else { continue }
                    let merged = Array(Set(entry.step.peers + untrusted)).sorted()
                    if merged != entry.step.peers {
                        var updated = entry.step
                        updated.peers = merged
                        ops.append(DeskOp(handle: entry.item.handle, body: .addRef(ref: DeskRef(kind: .step(updated)))))
                    }
                }
                ops.append(DeskOp(handle: entry.item.handle,
                    body: .appendNote(text: "Released: " + signal + (safeSummary.isEmpty ? "" : " " + safeSummary), author: "system",
                                      releaseCondition: When.signal(pattern).stored)))
            }
            guard !ops.isEmpty else { return false }
            try await store.commitUnlocked(ops, feed: feed)
            return true
        }
    }

    package static func releaseNews(
        _ expected: Entry, quote: String, door: String, record: String, peers: [String], elevated: [String],
        access: ICloudChatFileAccessPolicy.Ceiling?,
        canReleaseTainted: @Sendable (DeskStep) -> Bool, store: DeskStore, at now: Date
    ) async throws -> Bool {
        try await DurableFiles.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let state = try await store.now
            let cited = "Record: " + record + "."
            guard let item = state.items.first(where: { $0.handle == expected.item.handle }), let entry = Self.entry(item),
                  entry.step.when == expected.step.when, entry.step.filedAt == expected.step.filedAt,
                  case .news(let topic)? = entry.item.nextMove.when, entry.step.canRun, !isOver(entry, at: now),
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
                        let existing = entry(item), handingBack = filing.step.aim != nil && item.handsBack(directed: filing.directed)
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
                        if let entry = existing {
                            let updated = try await store.addQueueStep(step, replacing: entry, capturing: true, addition: addition,
                                handingBack: handingBack).entry
                            landing = PromiseLanding(id: updated.name, change: updated.item.updatedAt == item.updatedAt ? .reused : .updated)
                        } else {
                            try await store.attachCapturedStepUnlocked(step, to: item, addition: addition, handingBack: handingBack)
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

    public static func add(_ step: DeskStep, blockedOn: [String] = [], store: DeskStore) async throws -> (entry: Entry, change: Change) {
        try await store.addQueueStep(step, blockedOn: blockedOn)
    }

    package static func addResume(_ step: DeskStep, run: String, store: DeskStore) async throws {
        _ = try await store.addQueueStep(step, resumeRun: run)
    }

    public static func update(_ entry: Entry, step: DeskStep, store: DeskStore) async throws -> Entry {
        try await store.addQueueStep(step, replacing: entry).entry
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

    package static func finishCommitted(_ entry: Entry, dropped: Bool, why: String, store: DeskStore, sources: [String])
        async throws -> (closure: Closure, op: DeskOp, settlement: Result<Void, any Error>) {
        try await DurableFiles.withFileLock(store.opsPath) {
            guard let current = try await Self.entry(entry.item.handle, store: store),
                  current.item.updatedAt == entry.item.updatedAt else { throw Superseded() }
            guard let result = try await store.finishItem(current.item.handle, expectedUpdatedAt: current.item.updatedAt,
                outcomeSummary: why, canceled: dropped, sources: sources) else { throw Superseded() }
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
                do { try await finish(entry, dropped: false, why: "Taken by the card's continued turn.", store: store) }
                catch is Superseded { continue }
                catch {
                    nativeLog("[queue] %@ was taken by its card's turn but could not be closed; it stays open on the queue: %@", entry.item.handle,
                              error.localizedDescription)
                }
            }
        }
    }

    static func finish(
        _ requested: [DeskOp], items: [DeskItem], feed: DeskFeed, store: DeskStore,
        atomicBatch: Bool = false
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
        let committed = try await store.commitUnlocked(ops, feed: latest, atomicBatch: atomicBatch).ops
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
