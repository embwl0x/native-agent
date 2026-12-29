import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ProviderHolds.swift` | `ProviderHolds`: the one owner of what each account waits on, saved in `llm/provider_holds.json`; every model call passes here, waits without calling while its account is held, and goes on when the time comes, the account, model or sign-in changes, or an answer ends the hold; one ask knocks for all, the user's first |

public final class ProviderHolds: Sendable {
    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
    }

    static let relativePath = "llm/provider_holds.json"
    private static let roots = Mutex<[URL: ProviderHolds]>([:])

    public static func at(_ dataRoot: URL) -> ProviderHolds {
        let root = dataRoot.standardizedFileURL
        return roots.withLock { roots in
            if let holds = roots[root] { return holds }
            let holds = ProviderHolds(root)
            roots[root] = holds
            return holds
        }
    }

    private struct Saved: Codable {
        var schema = 1
        var holds: [ProviderHold]
    }
    private struct Waiter {
        let order: Int
        let asker: ProviderHold.Asker?
        var provider = "", account = ProviderHold.Account(), model = ""
        var waiting = false
        var from: Date?
        var wake: ScopedWaiter?

        func before(_ other: Waiter) -> Bool {
            let mine = asker?.person == true, theirs = other.asker?.person == true
            return mine == theirs ? order < other.order : mine
        }
    }
    private struct State {
        var holds: [ProviderHold]
        var waiters: [UUID: Waiter] = [:]
        var order = 0
        var knocking: [UUID: UUID] = [:]
        var refusedRuns: [UUID: Set<String>] = [:]
        var clock: Task<Void, Never>?
        var rung = Date.distantPast
        var watch: Task<Void, Never>?

        mutating func drop(_ ended: (ProviderHold) -> Bool) -> Bool {
            let over = Set(holds.compactMap { ended($0) ? $0.id : nil })
            guard !over.isEmpty else { return false }
            holds.removeAll { over.contains($0.id) }
            for id in over { (knocking[id], refusedRuns[id]) = (nil, nil) }
            return true
        }

        mutating func callAll() -> [ScopedWaiter] {
            let waiting = waiters.filter { $0.value.wake != nil }.sorted { $0.value.before($1.value) }
            for (id, _) in waiting { waiters[id]?.wake = nil }
            return waiting.compactMap(\.value.wake)
        }
    }
    private enum Verdict { case go(ProviderHold?), wait(ProviderHold, ScopedWaiter) }

    private let dataRoot: URL
    private let state: Mutex<State>
    private let saving = Mutex(())

    private init(_ dataRoot: URL) {
        self.dataRoot = dataRoot
        let path = dataRoot.appendingPathComponent(Self.relativePath)
        var holds: [ProviderHold] = []
        do {
            if let data = try ProviderStateValidation.dataIfPresent(at: path) {
                holds = try JSONDecoder().decode(Saved.self, from: data).holds.flatMap(\.byScope)
            }
        } catch { nativeLog("What the accounts were waiting on could not be read, so they are asked: %@", error.localizedDescription) }
        state = Mutex(State(holds: holds))
        if !holds.isEmpty { attend() }
    }

    func enter(_ asker: ProviderHold.Asker?) -> UUID {
        let id = UUID()
        state.withLock {
            $0.order += 1
            $0.waiters[id] = Waiter(order: $0.order, asker: asker)
        }
        return id
    }

    func leave(_ id: UUID) {
        let stood = state.withLock { state -> Bool in
            let waited = state.waiters.removeValue(forKey: id)?.from != nil
            let held = state.knocking.filter { $0.value == id }.map(\.key)
            for hold in held { state.knocking[hold] = nil }
            return waited || !held.isEmpty
        }
        if stood { changed(saves: false) }
    }

    public func holding(provider: String, model: String) -> ProviderHold? {
        guard state.withLock({ $0.holds.contains { $0.sharesLimit(with: provider) } }) else { return nil }
        let account = present(provider), now = Date()
        return state.withLock { state in
            state.holds.first { hold in
                guard hold.covers(provider: provider, account: account, model: model) else { return false }
                guard let next = hold.next, now >= next, state.knocking[hold.id] == nil else { return true }
                return state.waiters.values.contains { $0.waiting && hold.covers(provider: $0.provider, account: $0.account, model: $0.model) }
            }
        }
    }

    func asks(_ id: UUID, provider: String, model: String) {
        let account = present(provider)
        state.withLock { state in
            guard var me = state.waiters[id] else { return }
            (me.provider, me.account, me.model) = (provider, account, model)
            state.waiters[id] = me
        }
    }

    func pass(_ id: UUID, provider: String, model: String, call: LLMCall, moved: @Sendable () async throws -> Void) async throws -> Bool {
        var last: ProviderHold?, said: String?
        while true {
            try Self.stopped(call)
            let account = present(provider)
            switch state.withLock({ Self.admit(id, provider: provider, account: account, model: model, state: &$0) }) {
            case .go(let hold):
                passed(id, last == nil ? nil : hold ?? last, call: call)
                return last != nil
            case .wait(let hold, let wake):
                attend()
                try await moved()
                let line = hold.why(model: model)
                if said != line { await Self.say(line, hold, call: call) }
                (last, said) = (hold, line)
                try await Self.park(wake, call: call)
            }
        }
    }

    package enum Standing: Sendable { case ready(ModelAdmission), held(ProviderHold, model: String) }

    package func standing(_ call: LLMCall, reading read: @Sendable () async throws -> Standing) async throws -> ModelAdmission {
        let id = enter(call.asker)
        defer { leave(id) }
        var first: ProviderHold?, said: String?
        while true {
            let wake = ScopedWaiter()
            state.withLock {
                $0.waiters[id]?.waiting = true
                if $0.waiters[id]?.from == nil { $0.waiters[id]?.from = Date() }
                $0.waiters[id]?.wake = wake
            }
            attend()
            switch try await read() {
            case .ready(let admission):
                passed(id, first, call: call)
                return admission
            case .held(let hold, let model):
                let line = hold.why(model: model)
                if said != line { await Self.say(line, hold, call: call) }
                (first, said) = (first ?? hold, line)
                try await Self.park(wake, call: call)
            }
        }
    }

    func answered(_ id: UUID, sent: SentCredential?, provider: String, model: String) {
        let ended = state.withLock { state -> Bool in
            guard let account = sent?.account ?? state.waiters[id]?.account else { return false }
            var any = false
            for index in state.holds.indices where state.holds[index].sharesLimit(with: provider) && state.holds[index].stands(for: account) {
                switch state.holds[index].cause {
                case .authExpired, .codexCLISessionExpired: state.holds[index].models = []
                default:
                    guard state.holds[index].wide || state.holds[index].models.contains(model) else { continue }
                    state.holds[index].models.removeAll { $0 == model }
                    state.holds[index].wide = false
                }
                any = true
            }
            if any { _ = state.drop { $0.models.isEmpty } }
            return any
        }
        if ended { changed(saves: true) }
    }

    func refused(_ id: UUID, sent: SentCredential?, provider: String, model: String, cause: ProviderFailure, retryAfter: Int?) {
        let now = Date()
        let listed = cause != .modelUnavailable || ProviderRouter(dataRoot: dataRoot).catalogRows(provider).row(model)?.isOffered == true
        state.withLock { state in
            guard let account = sent?.account ?? state.waiters[id]?.account else { return }
            let hold: UUID
            if let index = state.holds.firstIndex(where: {
                guard $0.stands(for: account) else { return false }
                if cause.reportedReason == .window {
                    return $0.cause.reportedReason == .window && $0.sharesLimit(with: provider)
                }
                guard $0.provider == provider, $0.cause.reportedReason != .window else { return false }
                if cause == .modelUnavailable { return $0.cause == .modelUnavailable && $0.models.contains(model) }
                return $0.cause != .modelUnavailable
            }) {
                state.holds[index].refused(model, account: account, cause: cause, retryAfter: retryAfter, at: now)
                state.holds[index].listed = listed
                hold = state.holds[index].id
            } else {
                let new = ProviderHold(provider: provider, account: account, model: model, cause: cause, retryAfter: retryAfter, listed: listed, at: now)
                state.holds.append(new)
                hold = new.id
            }
            let run = state.waiters[id]?.asker?.run
            if let run { state.refusedRuns[hold, default: []].insert(run) }
            for (held, knocker) in state.knocking where knocker == id {
                if let run, state.holds.contains(where: { $0.id == held && $0.stands(for: account) }) {
                    state.refusedRuns[held, default: []].insert(run)
                }
                state.knocking[held] = nil
            }
        }
        changed(saves: true)
    }

    private static func admit(_ id: UUID, provider: String, account: ProviderHold.Account, model: String, state: inout State) -> Verdict {
        guard var me = state.waiters[id] else { return .go(nil) }
        (me.provider, me.account, me.model, me.waiting, me.wake) = (provider, account, model, false, nil)
        state.waiters[id] = me
        guard !state.holds.isEmpty else { return .go(nil) }
        let now = Date()
        let over = state.holds.filter { $0.covers(provider: provider, account: account, model: model) }
        let closed = over.first { hold in
            if let knocker = state.knocking[hold.id] { return knocker != id }
            if let asker = me.asker, asker.person, state.refusedRuns[hold.id]?.contains(asker.run) != true,
               hold.until == nil || hold.mayLiftEarly || !hold.models.contains(model) { return false }
            guard let next = hold.next, now >= next else { return true }
            return state.waiters.values.contains {
                $0.waiting && hold.covers(provider: $0.provider, account: $0.account, model: $0.model) && $0.before(me)
            }
        }
        if let closed {
            let wake = ScopedWaiter()
            state.waiters[id]?.waiting = true
            state.waiters[id]?.from = me.from ?? now
            state.waiters[id]?.wake = wake
            return .wait(closed, wake)
        }
        for hold in over { state.knocking[hold.id] = id }
        return .go(over.first)
    }

    private func passed(_ id: UUID, _ hold: ProviderHold?, call: LLMCall) {
        guard let hold, let asker = call.asker, let from = state.withLock({ $0.waiters[id]?.from }) else { return }
        call.turn?[HeldNote.self]?.waited(since: asker.since ?? from, for: hold)
    }

    private static func stopped(_ call: LLMCall) throws {
        try Task.checkCancellation()
        if call.replyWork?.isStopped == true { throw CancellationError() }
    }

    private static func park(_ wake: ScopedWaiter, call: LLMCall) async throws {
        let user = call.asker.flatMap { $0.person ? $0.run : nil }
        if let user { UserWaiting.shared.end(user) }
        let parked = Task { await wake.park() }
        call.replyWork?.own(parked)
        await withTaskCancellationHandler { await parked.value } onCancel: { parked.cancel() }
        try stopped(call)
        if let user { UserWaiting.shared.begin(user, serving: .user) }
    }

    private static func say(_ line: String, _ hold: ProviderHold, call: LLMCall) async {
        let cause = switch hold.cause {
        case .rateLimited: "rateLimited"
        case .quotaExceeded: "quotaExceeded"
        default: String(describing: hold.cause)
        }
        var facts: [String: JSONValue] = ["account": .string(hold.provider),
            "cause": .string(cause), "since": .string(hold.since.ISO8601Format())]
        if hold.cause != .modelUnavailable, hold.cause != .noModel { facts["reason"] = .string(hold.reason.rawValue) }
        switch hold.cause.timing {
        case .reset(let date): facts["reset"] = .string(date.ISO8601Format())
        case .pause(let date): facts["retryAfter"] = .string(date.ISO8601Format())
        case nil: break
        }
        if let next = hold.next { facts["next"] = .string(next.ISO8601Format()) }
        if let until = hold.until { facts["until"] = .string(until.ISO8601Format()) }
        await ProviderWire.status(kind: "account.waiting", detail: line, facts: facts, call: call)
    }

    private func present(_ provider: String) -> ProviderHold.Account {
        (try? LLMProviderStatusFeed.credential(providerID: provider, dataRoot: dataRoot)) ?? .init()
    }

    private func changed(saves: Bool) {
        if saves {
            saving.withLock { _ in
                let holds = state.withLock { $0.holds }
                do {
                    try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(Saved(holds: holds)), to: dataRoot.appendingPathComponent(Self.relativePath))
                } catch { nativeLog("What the accounts wait on was not saved; a restart asks them again: %@", error.localizedDescription) }
            }
        }
        attend()
        for wake in state.withLock({ $0.callAll() }) { wake.resume() }
        NotificationCenter.default.post(DidChange())
    }

    private func attend() {
        state.withLock { state in
            state.clock?.cancel()
            let last = min(state.rung, Date())
            let due = state.holds.compactMap(\.next).filter { $0 > last }.min()
            state.clock = due.map { due in
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
                    guard !Task.isCancelled, let self else { return }
                    self.state.withLock { $0.rung = Date() }
                    self.changed(saves: false)
                }
            }
            let idle = state.holds.isEmpty && !state.waiters.values.contains(where: \.waiting)
            if idle {
                state.watch?.cancel()
                state.watch = nil
            } else if state.watch == nil {
                let changes = FileChangeEvents(paths: Array(Set(ProviderRouter.choicePaths(dataRoot: dataRoot)
                    + ((try? ProviderRouter.observationPaths(dataRoot: dataRoot)) ?? []))))
                state.watch = Task { [weak self] in
                    defer { changes.cancel() }
                    for await _ in changes.stream {
                        guard !Task.isCancelled else { return }
                        self?.looked()
                    }
                }
            }
        }
    }

    private func looked() {
        let snapshot = state.withLock { $0.holds }
        var released: [UUID: ProviderHold] = [:]
        for (provider, holds) in Dictionary(grouping: snapshot, by: \.provider) {
            let account = present(provider)
            let catalog = holds.allSatisfy(\.listed) ? nil : ProviderRouter(dataRoot: dataRoot).catalogRows(provider)
            for hold in holds {
                if !hold.stands(for: account) {
                    released[hold.id] = hold
                } else if !hold.listed, let model = hold.models.first,
                          catalog?.row(model)?.isOffered == true {
                    released[hold.id] = hold
                }
            }
        }
        let ended = !released.isEmpty && state.withLock { state in state.drop { released[$0.id] == $0 } }
        if ended { return changed(saves: true) }
        for wake in state.withLock({ $0.callAll() }) { wake.resume() }
    }
}
