import Dispatch
import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `OwnedProgramRunner+Residents.swift` | Exact program bindings, warm helper pool and selected resident lifetimes |

extension OwnedProgramRunner {
    private struct Domain: Equatable, Sendable {
        let root: URL
        let helper: URL
        let profile: UUID?
    }
    private var domain: Domain { Domain(root: dataRoot.standardizedFileURL, helper: helperURL, profile: profileIdentity) }

    final class HelperSupervisor: Sendable {
        enum Idle: Sendable {
            case analyzer(OwnedProgramProcess)
            case bound(Channel)

            var process: OwnedProgramProcess {
                switch self {
                case .analyzer(let process): process
                case .bound(let channel): channel.process
                }
            }
            var program: OwnedProgram? {
                if case .bound(let channel) = self { return channel.program }
                return nil
            }
        }
        private struct State {
            var closed = false
            var filling = 0
            var standby: [(Domain, OwnedProgramProcess)] = []
            var idle: [(Domain, Idle)] = []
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

        private func take(_ runner: OwnedProgramRunner, program: OwnedProgram?) throws -> Idle? {
            let domain = runner.domain
            return try state.withLock { state in
                guard !state.closed else { throw CancellationError() }
                state.idle.removeAll { !$0.1.process.isRunning }
                guard let i = state.idle.lastIndex(where: { $0.0 == domain && $0.1.program == program }) else { return nil }
                return state.idle.remove(at: i).1
            }
        }
        func analyzer(_ runner: OwnedProgramRunner) throws -> OwnedProgramProcess {
            if case .analyzer(let process)? = try take(runner, program: nil) { return process }
            return try pristine(runner)
        }
        func hold(_ runner: OwnedProgramRunner, program: OwnedProgram) throws -> Held {
            if case .bound(let channel)? = try take(runner, program: program) {
                return Held(runner, channel: channel, release: .pool, reused: true)
            }
            return try Held(runner, channel: Channel(runner, program: program), release: .pool)
        }
        func recycle(_ helper: Idle, for runner: OwnedProgramRunner) {
            state.withLock { state in
                guard !state.closed, helper.process.isRunning else { helper.process.stop(); return }
                if state.idle.count == 8 { state.idle.removeFirst().1.process.stop() }
                state.idle.append((runner.domain, helper))
            }
        }

        func end() {
            state.withLock { state in
                state.closed = true
                state.standby.forEach { $0.1.stop() }
                state.idle.forEach { $0.1.process.stop() }
                state.standby.removeAll()
                state.idle.removeAll()
            }
        }
    }
    final class Residents: Sendable {
        private struct Slot {
            let program: OwnedProgram
            var channel: Channel?
            var held: (value: any AnyObject & Sendable, end: @Sendable () async -> Void)?
            var busy = false
            func stop() -> (@Sendable () async -> Void)? { channel?.process.stop(); return held?.end }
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
        func take(_ store: AbilityStore, program: OwnedProgram, runner: OwnedProgramRunner) throws -> Channel {
            try AbilityStore.withLock {
                try selected(store, program)
                return try state.withLock { pool in
                    let key = store.root.appendingPathComponent(program.id).path
                    try admit(key, in: pool)
                    if let slot = pool.slots[key] {
                        guard !slot.busy else {
                            throw SenseFailure(code: "busy", message: "Resident ability \(program.id) is already running; wait for its call to finish.")
                        }
                        if slot.program == program, let channel = slot.channel, channel.process.isRunning, channel.process.failure == nil {
                            pool.slots[key]?.busy = true
                            return channel
                        }
                        slot.channel?.process.stop(); pool.slots[key]?.channel = nil
                        if slot.program != program { retire(key, in: &pool); throw CancellationError() }
                    }
                    let channel = try Channel(runner, program: program, resident: true)
                    pool.slots[key, default: Slot(program: program)].channel = channel
                    pool.slots[key]?.busy = true
                    return channel
                }
            }
        }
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
        func release(_ key: String, channel: Channel) {
            state.withLock { pool in
                guard pool.slots[key]?.channel === channel else { return }
                pool.slots[key]?.busy = false
                if channel.process.isRunning { return }
                pool.slots[key]?.channel = nil
                if pool.slots[key]?.held == nil { pool.slots.removeValue(forKey: key) }
            }
        }
    }

    public func warmHelpers() { Self.helpers.warm(self) }
    final class Channel: Sendable {
        let program: OwnedProgram
        let process: OwnedProgramProcess
        private let binding = UUID().uuidString
        private let resident: Bool
        private enum Phase { case new, running, ready }
        private let phase = Mutex(Phase.new)

        init(_ runner: OwnedProgramRunner, program: OwnedProgram, resident: Bool = false) throws {
            try program.validate()
            guard program.kind != .sense else {
                throw SenseFailure(code: "bad_input", message: "Persistent senses require their source-bound runner adapter.")
            }
            self.program = program
            self.resident = resident
            process = try OwnedProgramRunner.helpers.pristine(runner)
        }

        func claim() throws -> Bool {
            try phase.withLock { phase in
                guard phase != .running else {
                    throw SenseFailure(code: "busy", message: "The program helper is already running a step.")
                }
                guard process.isRunning else {
                    throw process.failure ?? SenseFailure(code: "crashed", message: "The bound program helper stopped.")
                }
                defer { phase = .running }
                return phase == .new
            }
        }

        func send(first: Bool, input: Data?, dataRoot: URL, actions: ActionTasks, comparing: Bool) throws {
            var message: [String: JSONValue] = [
                "id": .int(1), "type": .string(first ? "bind" : "step"), "binding": .string(binding),
            ]
            if first {
                message["program"] = try .fromEncodable(program)
                message["freshContext"] = .bool(!resident)
            }
            if program.isPart {
                message["home"] = .string(FileManager.default.homeDirectoryForCurrentUser.path)
                let workspace = comparing ? NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot)
                    : try NativeAgentWorkspaceRoot.prepare(dataRoot: dataRoot)
                message["workspace"] = .string(workspace.path)
                message["dataRoot"] = .string(dataRoot.path)
                message["measurementSystem"] = .string(Locale.autoupdatingCurrent.measurementSystem == .us
                    ? "us"
                    : Locale.autoupdatingCurrent.measurementSystem == .metric ? "metric" : "other")
                message["locale"] = .string(UserLocale.current.identifier(.bcp47))
            }
            process.begin(id: 1, seconds: comparing ? 0.15 : program.seconds, onFailure: { actions.cancel() })
            try process.send(.object(message), flags: input == nil ? 0 : 2, payload: input ?? Data())
        }

        func finish(keep: Bool) {
            process.end(1)
            if !keep { process.stop() }
            phase.withLock { $0 = .ready }
        }
    }

    public final class Held: Sendable {
        let runner: OwnedProgramRunner
        let channel: Channel
        enum Release: Sendable {
            case pool, stop, resident(String), replay(String)
        }
        private let release: Release
        public let reused: Bool

        init(_ runner: OwnedProgramRunner, channel: Channel, release: Release = .stop, reused: Bool = false) {
            self.runner = runner
            self.channel = channel
            self.release = release
            self.reused = reused
        }
        deinit {
            switch release {
            case .pool: OwnedProgramRunner.helpers.recycle(.bound(channel), for: runner)
            case .resident(let key): OwnedProgramRunner.residents.release(key, channel: channel)
            case .replay(let key):
                channel.process.stop()
                OwnedProgramRunner.residents.unlease(key, program: channel.program)
            case .stop: channel.process.stop()
            }
        }
    }

    func hold(_ program: OwnedProgram, live: Bool, replay: Bool) async throws -> Held {
        try Task.checkCancellation()
        if live && program.isResident {
            let store = AbilityStore(dataRoot: dataRoot)
            try await Self.residents.settle(store, program: program)
            if replay {
                let key = try Self.residents.lease(store, program: program)
                do { return try Held(self, channel: Channel(self, program: program), release: .replay(key)) }
                catch {
                    Self.residents.unlease(key, program: program)
                    throw error
                }
            }
            let channel = try Self.residents.take(store, program: program, runner: self)
            let key = store.root.appendingPathComponent(program.id).path
            return Held(self, channel: channel, release: .resident(key))
        }
        if live && !replay && (program.isPart || program.entry == .face) {
            return try Self.helpers.hold(self, program: program)
        }
        return try Held(self, channel: Channel(self, program: program))
    }

    public func holdTurn(_ file: AbilityStore.File) throws -> Held {
        try Task.checkCancellation()
        guard file.kind == .turn else {
            throw SenseFailure(code: "bad_input", message: "Only a resident turn program can lease a turn helper.")
        }
        let program = OwnedProgram(kind: .turn, id: file.id, version: file.bodyDigest, source: file.body, entry: .run, resident: true)
        do {
            return try Self.helpers.hold(self, program: program)
        } catch let failure as SenseFailure where failure.code == "spawn_busy" {
            throw SenseFailure(code: "resource_unavailable",
                message: "Turn helper admission could not obtain process resources; no retry was started. \(failure.message)",
                remedy: failure.remedy)
        }
    }
    public static func holding<Held: AnyObject & Sendable>(_ program: OwnedProgram, dataRoot: URL, make: () -> Held,
                                                           end: @escaping @Sendable (Held) async -> Void) async throws -> Held {
        try await residents.holding(AbilityStore(dataRoot: dataRoot), program: program, make: make, end: end)
    }
    public static func endResidents() async { helpers.end(); await residents.end() }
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
