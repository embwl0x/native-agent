import Foundation
import Darwin
import Synchronization
@unsafe @preconcurrency import Dispatch
// Blueprint: | `ManagedProcess.swift` | Launch, observe and settle a managed process |

public final class ManagedProcess: @unchecked Sendable {
    public static func agentEnvironment(_ source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let names: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "PATH", "DOCKER_HOST", "DOCKER_CONTEXT"]
        return source.filter { names.contains($0.key) || $0.key.hasPrefix("LC_") }
    }

    public enum Priority: Sendable, Equatable { case utility, background }
    package enum Termination: Sendable {
        case exited(Int32)
        case signaled(Int32)

        package var status: Int32 {
            switch self {
            case .exited(let status), .signaled(let status): status
            }
        }
    }

    public var executableURL: URL?
    public var arguments: [String]?
    public var environment: [String: String]?
    public var currentDirectoryURL: URL?
    public var currentDirectoryDescriptor: Int32?
    public var inheritedDescriptor: (source: Int32, target: Int32)?
    public var standardInput: Any?
    public var standardOutput: Any?
    public var standardError: Any?
    public var qualityOfService: Priority?
    public var reapDescendantsOnExit = true
    public var terminationHandler: (@Sendable (ManagedProcess) -> Void)? {
        get { state.withLock { $0.handler } }
        set { state.withLock { $0.handler = newValue } }
    }
    public var life: TurnDeadline? {
        get { state.withLock { $0.life } }
        set { state.withLock { $0.life = newValue } }
    }
    public func callLife(what: String) -> CallLife? { state.withLock { $0.group }?.callLife(what: what) }

    private struct State {
        var group: OwnedProcessGroup?
        var announced = false
        var deadline: DispatchSourceTimer?
        var timedOut = false
        var handler: (@Sendable (ManagedProcess) -> Void)?
        var life: TurnDeadline?
        var lifeID: UUID?
    }
    private let state = Mutex(State())
    private let finished = DispatchGroup()

    public init() {}
    public var processIdentifier: Int32 { state.withLock { $0.group?.pid ?? 0 } }
    public var isRunning: Bool {
        guard let group = state.withLock({ $0.group }) else { return false }
        return group.leaderExitStatus == nil
    }
    package var termination: Termination? {
        guard let group = state.withLock({ $0.group }), group.failure == nil else { return nil }
        return group.leaderTermination
    }
    public var terminationStatus: Int32 { termination?.status ?? -1 }
    public var terminationError: String? { state.withLock { $0.group }?.failure }
    public var timedOut: Bool { state.withLock { $0.timedOut } }
    public var groupSnapshot: ProcessTreeSnapshot {
        let group = state.withLock { $0.group }
        return ProcessTreeSnapshot(rootPID: group?.pid ?? 0, rootIdentity: nil,
            descendants: [], groupOwnerID: group?.identity)
    }

    public func run(timeout: TimeInterval? = nil) throws {
        guard let executableURL else { throw POSIXError(.EINVAL) }
        if let timeout, !timeout.isFinite || timeout <= 0 { throw POSIXError(.EINVAL) }
        guard currentDirectoryDescriptor == nil || currentDirectoryURL == nil else { throw POSIXError(.EINVAL) }
        guard state.withLock({ $0.group == nil }) else { throw POSIXError(.EALREADY) }
        let group = try OwnedProcessGroup.spawn(executable: executableURL.path,
            arguments: arguments ?? [], directory: currentDirectoryURL,
            environment: environment ?? Self.agentEnvironment(),
            input: standardInput, output: standardOutput, errors: standardError,
            qualityOfService: qualityOfService, directoryDescriptor: currentDirectoryDescriptor,
            inheritedDescriptor: inheritedDescriptor)
        finished.enter()
        state.withLock { $0.group = group }
        if let life = self.life {
            let id = life.attach(group.callLife(what: "the process \(executableURL.lastPathComponent)"))
            state.withLock { $0.lifeID = id }
        }
        group.onFailure = { [weak self] in self?.announce() }
        if let timeout {
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { [weak self] in self?.expire() }
            state.withLock { $0.deadline = timer }
            timer.resume()
        }
        var closed = Set<ObjectIdentifier>()
        for (value, isInput) in [(standardInput, true), (standardOutput, false), (standardError, false)] {
            guard let pipe = value as? Pipe else { continue }
            let handle = isInput ? pipe.fileHandleForReading : pipe.fileHandleForWriting
            guard closed.insert(ObjectIdentifier(handle)).inserted else { continue }
            do { try handle.close() }
            catch {
                if group.send(SIGSTOP), group.send(SIGKILL) { group.observeStop() }
                group.recordFailure("""
                    The parent's child-side pipe could not close after spawn: \(error.localizedDescription). The process launched; effects are unknown.
                    """)
            }
        }
        let reapDescendants = reapDescendantsOnExit
        DispatchQueue.global(qos: .utility).async { [self, group] in
            do { try group.waitForLeaderExit() }
            catch {
                group.recordFailure("Child exit observation failed: \(error.localizedDescription)")
                announce()
                return
            }
            let settled = (!reapDescendants && !group.terminationRequested) || group.closeExitedGroup()
            if settled { group.reapExitedLeader() }
            announce()
        }
    }

    public func waitForSettlement() { finished.wait() }

    private func expire() {
        let group = state.withLock { state -> OwnedProcessGroup? in
            guard !state.announced, let group = state.group else { return nil }
            state.timedOut = true
            return group
        }
        if let group, group.send(SIGSTOP), group.send(SIGKILL) { group.observeStop() }
    }

    private func announce() {
        let (first, handler, watched): (Bool, (@Sendable (ManagedProcess) -> Void)?, (TurnDeadline, UUID)?) = state.withLock {
            guard !$0.announced else { return (false, nil, nil) }
            $0.announced = true
            $0.deadline?.cancel()
            $0.deadline = nil
            var watched: (TurnDeadline, UUID)?
            if let life = $0.life, let id = $0.lifeID { watched = (life, id) }
            $0.lifeID = nil
            return (true, $0.handler, watched)
        }
        guard first else { return }
        if case let (life, id)? = watched { life.detach(id) }
        DispatchQueue.global(qos: .utility).async { [self] in
            finished.leave()
            handler?(self)
        }
    }
}

enum ProcessExitObservation {
    static func wait(pid: pid_t, isCurrent: () throws -> Bool = { true }) throws {
        guard pid > 0 else { throw POSIXError(.EINVAL) }
        guard let descriptor = OwnedFD(raw: kqueue()) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard fcntl(descriptor.raw, F_SETFD, FD_CLOEXEC) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var registration = unsafe kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC),
                                  flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT | EV_RECEIPT),
                                  fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        var event = unsafe kevent()
        let registered = unsafe kevent(descriptor.raw, &registration, 1, &event, 1, nil)
        guard registered >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard registered == 1, unsafe event.flags & UInt16(EV_ERROR) != 0 else {
            throw NSError(domain: "NativeAgent.ProcessExit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The kernel did not acknowledge the process-exit observation."])
        }
        if unsafe event.data == Int(ESRCH) { return }
        guard unsafe event.data == 0 else { throw unsafe NSError(domain: NSPOSIXErrorDomain, code: event.data) }
        guard try isCurrent() else { return }
        var observed: Int32
        repeat { observed = unsafe kevent(descriptor.raw, nil, 0, &event, 1, nil) }
        while observed == -1 && errno == EINTR
        guard observed >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard observed == 1, unsafe event.filter == Int16(EVFILT_PROC), unsafe event.ident == UInt(pid),
              unsafe event.fflags & UInt32(NOTE_EXIT) != 0, unsafe event.flags & UInt16(EV_ERROR) == 0 else {
            throw NSError(domain: "NativeAgent.ProcessExit", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The kernel returned an invalid process-exit event."])
        }
    }
}
