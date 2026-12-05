import Dispatch
import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `OwnedProgramRunner+Residents.swift` | Warm helper pool, selected resident lifetimes and held process leases |

extension OwnedProgramRunner {
    private struct Domain: Equatable, Sendable {
        let root: URL
        let helper: URL
        let profile: UUID?
    }
    private var domain: Domain { Domain(root: dataRoot.standardizedFileURL, helper: helperURL, profile: profileIdentity) }

    final class HelperSupervisor: Sendable {
        private struct State {
            var closed = false
            var filling = 0
            var standby: [(Domain, OwnedProgramProcess)] = []
            var idle: [(Domain, OwnedProgram?, OwnedProgramProcess)] = []
        }
        private let state = Mutex(State())

        func warm(_ runner: OwnedProgramRunner) {
            let slots = state.withLock { state in
                let slots = state.closed ? 0 : max(0, 2 - state.standby.count - state.filling)
                state.filling += slots
                return slots
            }
            for _ in 0..<slots {
                DispatchQueue.global(qos: .utility).async { [self] in
                    do {
                        let process = try runner.spawn { [weak self] process in
                            guard let self else { return }
                            let lost = state.withLock { state in
                                guard let i = state.standby.firstIndex(where: { $0.1 === process }) else { return false }
                                state.standby.remove(at: i)
                                return true
                            }
                            if lost { warm(runner) }
                        }
                        let exited = state.withLock { state in
                            state.filling -= 1
                            if state.closed { process.stop() }
                            else if !process.isRunning { return true }
                            else { state.standby.append((runner.domain, process)) }
                            return false
                        }
                        if exited { warm(runner) }
                    } catch {
                        state.withLock { state in state.filling -= 1 }
                        ModuleLog.app("[program] standby launch failed: %@", error.localizedDescription)
                    }
                }
            }
        }

        func pristine(_ runner: OwnedProgramRunner) throws -> OwnedProgramProcess {
            let kept: OwnedProgramProcess? = try state.withLock { state in
                guard !state.closed else { throw CancellationError() }
                guard let i = state.standby.firstIndex(where: { $0.0 == runner.domain && $0.1.isReady }) else {
                    if state.standby.count == 2, let other = state.standby.firstIndex(where: { $0.0 != runner.domain }) {
                        state.standby.remove(at: other).1.stop()
                    }
                    return nil
                }
                return state.standby.remove(at: i).1
            }
            defer { warm(runner) }
            let process = try kept ?? runner.spawn()
            guard state.withLock({ !$0.closed }) else { process.stop(); throw CancellationError() }
            return process
        }

        func take(_ runner: OwnedProgramRunner, program: OwnedProgram?) throws -> Held {
            let domain = runner.domain
            let kept: OwnedProgramProcess? = try state.withLock { state in
                guard !state.closed else { throw CancellationError() }
                state.idle.removeAll { !$0.2.isRunning }
                guard let i = state.idle.lastIndex(where: { $0.0 == domain && $0.1 == program }) else { return nil }
                return state.idle.remove(at: i).2
            }
            let process = try kept ?? pristine(runner)
            return Held(process, reused: kept != nil) { [self] process in
                state.withLock { state in
                    guard !state.closed, process.isRunning else { process.stop(); return }
                    if state.idle.count == 8 { state.idle.removeFirst().2.stop() }
                    state.idle.append((domain, program, process))
                }
            }
        }

        func end() {
            state.withLock { state in
                state.closed = true
                state.standby.forEach { $0.1.stop() }
                state.idle.forEach { $0.2.stop() }
                state.standby.removeAll()
                state.idle.removeAll()
            }
        }
    }
    final class Residents: Sendable {
        /// Resident holdings must outlive helpers dropped by failed runs.
        private struct Slot {
            let program: OwnedProgram
            var process: OwnedProgramProcess?
            var held: (value: any AnyObject & Sendable, end: @Sendable () async -> Void)?
            var busy = false
            func stop() -> (@Sendable () async -> Void)? { process?.stop(); return held?.end }
        }
        private struct State {
            var closed = false
            var teardowns: [String: (id: UUID, task: Task<Void, Never>)] = [:]
            var slots: [String: Slot] = [:] {
                didSet {
                    for key in Array(vacancies.keys) where slots[key]?.busy != true && teardowns[key] == nil {
                        vacancies.removeValue(forKey: key)?.forEach { $0.resume() }
                    }
                }
            }
            var turnedAway: Set<String> = []
            var vacancies: [String: [ScopedWaiter]] = [:]
        }
        private let state = Mutex(State())
        private let observer = Mutex<HeldHandle<NSObjectProtocol>?>(nil)
        init() {
            let token = NotificationCenter.default.observeSynchronously(for: AbilityStore.DidChange.self) { [weak self] change in
                guard let self else { return }
                self.state.withLock { self.retire(change.path, in: &$0) }
            }
            let held = HeldHandle(token)
            observer.withLock { $0 = held }
        }
        /// Under the pool lock, remove admission before starting retained teardown.
        private func retire(_ key: String, in pool: inout State) {
            guard let slot = pool.slots[key] else { return }
            if let end = slot.stop() {
                let id = UUID()
                pool.teardowns[key] = (id, Task {
                    await end()
                    self.state.withLock { pool in
                        guard pool.teardowns[key]?.id == id else { return }
                        pool.teardowns.removeValue(forKey: key)
                        pool.vacancies.removeValue(forKey: key)?.forEach { $0.resume() }
                    }
                })
            }
            pool.slots.removeValue(forKey: key)
        }
        func settle(_ store: AbilityStore, program: OwnedProgram) async throws {
            try Task.checkCancellation()
            let key = store.root.appendingPathComponent(program.id).path
            while let flight = try AbilityStore.withLock({ () throws -> Task<Void, Never>? in
                // Revalidate after teardown awaits so stale callers cannot retire or replace their successors.
                try selected(store, program)
                return try state.withLock { pool in
                    guard !pool.closed else { throw CancellationError() }
                    if let slot = pool.slots[key], slot.program != program { retire(key, in: &pool) }
                    return pool.teardowns[key]?.task
                }
            }) {
                await flight.value
                try Task.checkCancellation()
            }
        }
        private func admit(_ key: String, in pool: borrowing State) throws {
            guard !pool.closed, pool.teardowns[key] == nil else { throw CancellationError() }
        }
        private func selected(_ store: AbilityStore, _ program: OwnedProgram) throws {
            guard let selected = try store.read(id: program.id), selected.kind == .part,
                  selected.record["codeFingerprint"] == .string(program.version), selected.bodyDigest == program.digest,
                  selected.metadata["resident"] == .bool(true),
                  [JSONValue.string("active"), .string("installed")].contains(selected.record["status"] ?? .null) else {
                throw SenseFailure(code: "state_changed", message: "The selected ability was stopped or replaced. Nothing more ran.")
            }
        }
        func holding<Held: AnyObject & Sendable>(_ store: AbilityStore, program: OwnedProgram, make: () -> Held,
                                                 end: @escaping @Sendable (Held) async -> Void) async throws -> Held {
            try await settle(store, program: program)
            return try AbilityStore.withLock {
                try selected(store, program)
                return try state.withLock { pool in
                    let key = store.root.appendingPathComponent(program.id).path
                    try admit(key, in: pool)
                    if let slot = pool.slots[key], slot.program != program { retire(key, in: &pool); throw CancellationError() }
                    if pool.slots[key] == nil { pool.slots[key] = Slot(program: program) }
                    if let value = pool.slots[key]?.held?.value as? Held { return value }
                    let value = make()
                    pool.slots[key]?.held = (value, { await end(value) })
                    return value
                }
            }
        }
        func turnAway(_ key: String) { state.withLock { pool in _ = pool.turnedAway.insert(key) } }
        func waitIfTurnedAway(_ key: String, deadline: ContinuousClock.Instant?) async -> Bool {
            guard state.withLock({ $0.turnedAway.remove(key) != nil }) else { return false }
            let vacancy = ScopedWaiter()
            state.withLock { pool in
                if !pool.closed && (pool.slots[key]?.busy == true || pool.teardowns[key] != nil) { pool.vacancies[key, default: []].append(vacancy) }
                else { vacancy.resume() }
            }
            await vacancy.park(budget: .init(deadline: deadline))
            state.withLock { pool in
                pool.vacancies[key]?.removeAll { $0 === vacancy }
                if pool.vacancies[key]?.isEmpty == true { pool.vacancies.removeValue(forKey: key) }
            }
            if Task.isCancelled { ModuleLog.app("[resident] cancelled vacancy wait released: %@", URL(fileURLWithPath: key).lastPathComponent) }
            return true
        }
        func end() async {
            let flights = state.withLock { pool in
                pool.closed = true
                for key in Array(pool.slots.keys) { retire(key, in: &pool) }
                for waiting in pool.vacancies.values { waiting.forEach { $0.resume() } }
                pool.vacancies.removeAll(); pool.turnedAway.removeAll()
                return pool.teardowns.values.map(\.task)
            }
            observer.withLock { token in
                if let token { NotificationCenter.default.removeObserver(token.value) }
                token = nil
            }
            for flight in flights { await flight.value }
        }
        func take(_ store: AbilityStore, program: OwnedProgram, create: () throws -> OwnedProgramProcess) throws -> OwnedProgramProcess {
            // Selection and lease publication share the mutation lock in store/pool order.
            try AbilityStore.withLock {
                try selected(store, program)
                return try state.withLock { pool in
                    let key = store.root.appendingPathComponent(program.id).path
                    try admit(key, in: pool)
                    if let slot = pool.slots[key] {
                        guard !slot.busy else {
                            throw SenseFailure(code: "busy", message: "Resident ability \(program.id) is already running; wait for its call to finish.")
                        }
                        if slot.program == program, let process = slot.process, process.isRunning, process.failure == nil {
                            pool.slots[key]?.busy = true
                            return process
                        }
                        slot.process?.stop(); pool.slots[key]?.process = nil
                        if slot.program != program { retire(key, in: &pool); throw CancellationError() }
                    }
                    let process = try create()
                    pool.slots[key, default: Slot(program: program)].process = process
                    pool.slots[key]?.busy = true
                    return process
                }
            }
        }
        /// Resume takes the resident slot's exclusive lease so live calls cannot overlap its holdings.
        func lease(_ store: AbilityStore, program: OwnedProgram) throws -> String {
            try AbilityStore.withLock {
                try selected(store, program)
                return try state.withLock { pool in
                    let key = store.root.appendingPathComponent(program.id).path
                    try admit(key, in: pool)
                    guard pool.slots[key]?.busy != true else {
                        throw SenseFailure(code: "busy", message: "Resident ability \(program.id) is already running; wait for its call to finish.")
                    }
                    pool.slots[key, default: Slot(program: program)].busy = true
                    return key
                }
            }
        }
        func unlease(_ key: String, program: OwnedProgram) {
            state.withLock { pool in if pool.slots[key]?.program == program { pool.slots[key]?.busy = false } }
        }
        func release(_ key: String, process: OwnedProgramProcess, keep: Bool) {
            state.withLock { pool in
                guard pool.slots[key]?.process === process else { return }
                pool.slots[key]?.busy = false
                if keep { return }
                // A failed run drops its helper and context without releasing resident holdings.
                process.stop(); pool.slots[key]?.process = nil
                if pool.slots[key]?.held == nil { pool.slots.removeValue(forKey: key) }
            }
        }
    }

    public func warmHelpers() { Self.helpers.warm(self) }
    public final class Held: Sendable {
        let process: OwnedProgramProcess
        public let reused: Bool
        private let release: (@Sendable (OwnedProgramProcess) -> Void)?
        fileprivate init(_ process: OwnedProgramProcess, reused: Bool = false,
                         release: (@Sendable (OwnedProgramProcess) -> Void)? = nil) {
            self.process = process; self.reused = reused; self.release = release
        }
        deinit { if let release { release(process) } else { process.stop() } }
    }
    public func hold() throws -> Held { Held(try Self.helpers.pristine(self)) }
    /// Attempt admission once without capacity waits so callers can end accepted turns even if helper resources never become available.
    public func holdTurn(_ program: OwnedProgram) throws -> Held {
        try Task.checkCancellation()
        guard program.kind == .turn, program.isResident else {
            throw SenseFailure(code: "bad_input", message: "Only a resident turn program can lease a turn helper.")
        }
        do {
            return try Self.helpers.take(self, program: program)
        } catch let failure as SenseFailure where failure.code == "spawn_busy" {
            throw SenseFailure(code: "resource_unavailable",
                message: "Turn helper admission could not obtain process resources; no retry was started. \(failure.message)",
                remedy: failure.remedy)
        }
    }
    /// Keep holdings for the selected resident lifetime, ending only with selection changes or app quit, never with a completed or failed run.
    public static func holding<Held: AnyObject & Sendable>(_ program: OwnedProgram, dataRoot: URL, make: () -> Held,
                                                           end: @escaping @Sendable (Held) async -> Void) async throws -> Held {
        try await residents.holding(AbilityStore(dataRoot: dataRoot), program: program, make: make, end: end)
    }
    public static func endResidents() async { helpers.end(); await residents.end() }
    /// Wait only for release, cancellation or the supplied deadline; wake is not proof of vacancy, so revalidate admission afterward.
    public static func waitedForSlot(_ id: String, dataRoot: URL, deadline: ContinuousClock.Instant?) async -> Bool {
        await residents.waitIfTurnedAway(AbilityStore(dataRoot: dataRoot).root.appendingPathComponent(id).path, deadline: deadline)
    }
    private func spawn(onExit: @escaping @Sendable (OwnedProgramProcess) -> Void = { _ in }) throws -> OwnedProgramProcess {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("program-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        do { return try OwnedProgramProcess(helper: helperURL, profile: sandboxProfile(scratch), scratch: scratch, onExit: onExit) }
        catch { try? FileManager.default.removeItem(at: scratch); throw error }
    }
}
