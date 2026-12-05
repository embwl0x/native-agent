import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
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

    /// Revalidate under the canonical lock so earlier closure or refiling wins.
    public static func releaseSignal(
        _ signal: String, summary: String, peers: [String] = [],
        canReleaseTainted: @Sendable (DeskStep) -> Bool = { $0.action == nil && $0.say == nil },
        store: SwiftNativeDeskStore, at now: Date
    ) async throws -> Bool {
        guard !signal.hasPrefix("schedule:"), !["held", "resumed"].contains(signal) else { return false }
        return try await SwiftNativePersistenceCore.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let state = try store.inCurrentLife(SwiftNativeDeskStore.compact(base: feed.base, feed.ops))
            let untrusted = peers.filter { !CapabilityLifecycle.ownerTrusts(store.dataRoot, $0) }
            let safeSummary = untrusted.isEmpty ? summary : ""
            var ops: [DeskOp] = []
            for entry in entries(state) {
                guard case .signal(let pattern)? = when(entry), entry.step.status != "stopped",
                      !isOver(entry, at: now), signalMatches(signal, pattern: pattern, dataRoot: store.dataRoot) else { continue }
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

    /// Revalidate the weighed snapshot and topic under the lock that appends the release. Each news line that touches the step is its own release.
    public static func releaseNews(_ expected: Entry, summary: String, store: SwiftNativeDeskStore, at now: Date) async throws -> Bool {
        try await SwiftNativePersistenceCore.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let state = try store.inCurrentLife(SwiftNativeDeskStore.compact(base: feed.base, feed.ops))
            guard let item = state.items.first(where: { $0.handle == expected.item.handle }), let entry = Self.entry(item),
                  entry.step.when == expected.step.when, entry.step.filedAt == expected.step.filedAt,
                  case .news(let topic)? = when(entry), entry.step.status != "stopped", !isOver(entry, at: now) else { return false }
            let op = DeskOp(handle: item.handle,
                body: .appendNote(text: "Released: news: " + summary, author: "system", releaseCondition: When.news(topic).stored))
            try await store.commitUnlocked([op], feed: feed)
            return true
        }
    }

    public enum Change: String, Sendable { case added, reused, updated }

    public struct PromiseFiling: Sendable {
        public let target: String?
        public let step: DeskStep
        public init(target: String?, step: DeskStep) {
            self.target = target; self.step = step
        }
    }

    public struct PromiseLanding: Sendable {
        public let id: String
        public let change: Change
    }

    public static func capture(_ filings: [PromiseFiling], store: SwiftNativeDeskStore) async throws
        -> [Result<PromiseLanding, Error>] {
        try await SwiftNativePersistenceCore.withFileLock(store.opsPath) {
            let current = try await store.liveState().items.filter(carries)
            var results: [Result<PromiseLanding, Error>] = []
            for filing in filings {
                guard !Task.isCancelled else { break }
                do {
                    let landing: PromiseLanding
                    if let target = filing.target {
                        guard let item = current.first(where: { $0.handle == target }) else { throw DeskError.unknownHandle(target) }
                        var step = filing.step
                        if let previous = item.step {
                            step = previous
                            step.words = filing.step.words
                            step.when = filing.step.when
                            step.card = filing.step.card
                            step.source = filing.step.source
                            step.promiseCaptures = filing.step.promiseCaptures
                            step.peers = filing.step.peers
                            step.elevated = filing.step.elevated
                            step.fileAccessCeiling = filing.step.fileAccessCeiling
                            step.preserveOrigin(of: previous)
                        }
                        if let entry = entry(item) {
                            let updated = try await update(entry, step: step, store: store)
                            landing = PromiseLanding(id: updated.name, change: updated.step == entry.step ? .reused : .updated)
                        } else {
                            try await store.attachCapturedStepUnlocked(step, to: item.handle)
                            landing = PromiseLanding(id: "desk." + item.alias, change: .updated)
                        }
                    } else {
                        let queued = try await store.addQueueStep(filing.step, matchingWords: false)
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

    /// Refiling preserves origin and peer steering; inferred repeats cannot overwrite conditions or unlink cards.
    public static func add(_ step: DeskStep, store: SwiftNativeDeskStore) async throws -> (entry: Entry, change: Change) {
        try await store.addQueueStep(step)
    }

    package static func addResume(_ step: DeskStep, run: String, store: SwiftNativeDeskStore) async throws {
        _ = try await store.addQueueStep(step, resumeRun: run)
    }

    public static func update(_ entry: Entry, step: DeskStep, store: SwiftNativeDeskStore) async throws -> Entry {
        try await store.addQueueStep(step, replacing: entry).entry
    }

    public struct Superseded: Error, LocalizedError, Sendable {
        public init() {}
        public var errorDescription: String? { "The queued step changed or closed before settlement; the newer state was kept." }
    }

    public enum Closure: Sendable, Equatable { case requested, finishedHabit }

    /// Close only the unchanged snapshot. A saved once-habit settlement may itself commit the ending.
    @discardableResult
    public static func finish(_ entry: Entry, dropped: Bool, why: String, store: SwiftNativeDeskStore) async throws -> Closure {
        try await SwiftNativePersistenceCore.withFileLock(store.opsPath) {
            guard let current = try await Self.entry(entry.item.handle, store: store),
                  current.item.updatedAt == entry.item.updatedAt else { throw Superseded() }
            let debts = try await MyQueueCarried.owedSettlements(dataRoot: store.dataRoot).filter {
                $0.item.objectValue?["handle"] == .string(entry.item.handle)
            }
            guard !debts.isEmpty else {
                try await close(current, dropped: dropped, why: why, store: store)
                return .requested
            }
            for debt in debts { try await MyQueueCarried.finish(debt, store: store, closingStep: true) }
            guard let remaining = try await Self.entry(entry.item.handle, store: store) else { return .finishedHabit }
            try await close(remaining, dropped: dropped, why: why, store: store)
            return .requested
        }
    }

    static func close(_ entry: Entry, dropped: Bool, why: String, store: SwiftNativeDeskStore) async throws {
        let run = resumeRun(findingKey: entry.item.findingKey)
        let abandonment = try (dropped ? run : nil).map { try PartRunStore.ClaimOwnership($0, root: store.dataRoot) }
        guard try await store.closeItemIfUnchanged(entry.item.handle, expectedUpdatedAt: entry.item.updatedAt,
                                                   outcomeSummary: why, canceled: dropped) != nil else {
            throw Superseded()
        }
        if let run {
            let result: Result<Void, RunCleanupFailure> = await settle {
                do {
                    if let abandonment { try abandonment.abandon() }
                    else { try PartRunStore.discard(run, root: store.dataRoot) }
                    return .success(())
                } catch { return .failure(RunCleanupFailure(entry: entry, dropped: dropped, runID: run, underlying: error)) }
            }
            try result.get()
        }
    }

    public struct RunCleanupFailure: Error, LocalizedError, Sendable {
        public let entry: Entry
        public let dropped: Bool
        public let runID: String
        public let underlying: any Error
        public var errorDescription: String? { underlying.localizedDescription }
    }

    package static func releaseFinishedRun(findingKey: String?, dropped: Bool, store: SwiftNativeDeskStore) throws {
        if let run = resumeRun(findingKey: findingKey) {
            if dropped { try abandonDroppedRun(run, store: store) }
            else { try PartRunStore.discard(run, root: store.dataRoot) }
        }
    }

    /// An explicit repeat of a drop can settle a retained checkpoint after the close has already landed.
    @discardableResult
    package static func abandonDroppedRun(_ run: String, store: SwiftNativeDeskStore) throws -> Bool {
        try PartRunStore.ClaimOwnership(run, root: store.dataRoot).abandon()
    }

    /// Stopped runs retain landed holds while their resume step waits for an own turn.
    public static func skillRunPrefix(skill: String, run: String) -> String { "Resume \(skill) run \(run):" }

    package static func resumeRun(findingKey: String?) -> String? {
        guard let findingKey, findingKey.range(of: #"^ability\.resume:run-[0-9a-f]{8}$"#, options: .regularExpression) != nil else { return nil }
        return String(findingKey.dropFirst("ability.resume:".count))
    }

    public static func skillRunWords(skill: String, run: String, question: String, held: [String]) -> String {
        skillRunPrefix(skill: skill, run: run) + " \(question) (held by run \(run)"
            + (held.isEmpty ? "" : ": " + held.joined(separator: ", ")) + ")"
    }

    public static func entry(_ handle: String, store: SwiftNativeDeskStore) async throws -> Entry? {
        try await store.liveState().items.first { $0.handle == handle }.flatMap(entry)
    }
}
