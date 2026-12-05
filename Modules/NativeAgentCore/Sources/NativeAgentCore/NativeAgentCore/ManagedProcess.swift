import Foundation
import Darwin
import Synchronization
@unsafe @preconcurrency import Dispatch
// Blueprint: | `ManagedProcess.swift` | Launch, observe and settle a managed process |

/// A child whose process group is established by posix_spawn, before any child code runs. The waitable leader reserves the PID/PGID until settlement ends.
// The launch configuration accepts Any pipe and file-handle values for standard I/O.
public final class ManagedProcess: @unchecked Sendable {
    /// Child processes receive user identity, locale, executable lookup and Docker daemon selectors, never app credentials.
    public static func agentEnvironment(_ source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let names: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "PATH", "DOCKER_HOST", "DOCKER_CONTEXT"]
        return source.filter { names.contains($0.key) || $0.key.hasPrefix("LC_") }
    }

    /// These are the two process QoS classes accepted by Darwin's spawn API.
    public enum Priority: Sendable, Equatable { case utility, background }
    public var executableURL: URL?
    public var arguments: [String]?
    public var environment: [String: String]?
    public var currentDirectoryURL: URL?
    /// Borrowed until run returns; fchdir binds launch to this verified inode.
    public var currentDirectoryDescriptor: Int32?
    public var inheritedDescriptor: (source: Int32, target: Int32)?
    public var standardInput: Any?
    public var standardOutput: Any?
    public var standardError: Any?
    public var qualityOfService: Priority?
    /// An explicit launch that hands a background app to the user may relinquish descendants on ordinary exit. Stop always closes the group.
    public var reapDescendantsOnExit = true
    public var terminationHandler: (@Sendable (ManagedProcess) -> Void)? {
        get { state.withLock { $0.handler } }
        set { state.withLock { $0.handler = newValue } }
    }
    /// The watch of the call that waits on this process: launch attaches the process as what the call waits on, its output is the call's
    /// life (the capture owner reports it), and exit detaches it. A running process is alive however quiet it is.
    public var life: TurnDeadline? {
        get { state.withLock { $0.life } }
        set { state.withLock { $0.life = newValue } }
    }
    public func callLife(what: String) -> CallLife? { state.withLock { $0.group }?.callLife(what: what) }

    private struct State {
        var group: OwnedProcessGroup?
        var exited = false
        var announced = false
        var status: Int32 = -1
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
    public var isRunning: Bool { state.withLock { $0.group != nil && !$0.exited } }
    public var terminationStatus: Int32 { terminationError == nil ? state.withLock { $0.status } : -1 }
    public var terminationError: String? { state.withLock { $0.group }?.failure }
    public var timedOut: Bool { state.withLock { $0.timedOut } }
    /// The original lease survives PID reuse; cancellation never reacquires a different process's authority from its numeric PID.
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
        // The parent must not retain the child's side of a pipe: otherwise physical exit can never produce EOF for the existing capture owner.
        var closed = Set<ObjectIdentifier>()
        for (value, isInput) in [(standardInput, true), (standardOutput, false), (standardError, false)] {
            guard let pipe = value as? Pipe else { continue }
            let handle = isInput ? pipe.fileHandleForReading : pipe.fileHandleForWriting
            guard closed.insert(ObjectIdentifier(handle)).inserted else { continue }
            do { try handle.close() }
            catch {
                // A capture setup failure cannot retire its only deadline while leaving the launched effect running. Close this same lease.
                if group.send(SIGSTOP), group.send(SIGKILL) { group.observeStop() }
                group.recordFailure("""
                    The parent's child-side pipe could not close after spawn: \(error.localizedDescription). The process launched; effects are unknown.
                    """)
            }
        }
        let reapDescendants = reapDescendantsOnExit
        DispatchQueue.global(qos: .utility).async { [self, group] in
            do { try ProcessExitObservation.wait(pid: group.pid) }
            catch {
                group.recordFailure("Child exit observation failed: \(error.localizedDescription)")
                announce()
                return
            }
            var info = siginfo_t()
            var result: Int32
            repeat {
                result = waitid(P_PID, id_t(group.pid), &info, WEXITED | WNOWAIT)
            } while result == -1 && errno == EINTR
            guard result == 0 else {
                group.recordFailure("Child exit read failed: \(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription)")
                announce()
                return
            }
            guard info.si_pid == group.pid,
                  info.si_code == CLD_EXITED || info.si_code == CLD_KILLED || info.si_code == CLD_DUMPED else {
                group.recordFailure("Child exit state could not be read after its kernel exit event. The waitable leader remains owned.")
                announce()
                return
            }
            state.withLock { $0.exited = true; $0.status = info.si_status }
            let settled = (!reapDescendants && !group.terminationRequested) || group.closeExitedGroup()
            if settled { group.reapExitedLeader() }
            announce()
        }
    }

    /// Joins the owner's terminal observation, which can explicitly report an incomplete stop. A failed signal never pretends that the child exited.
    public func waitForSettlement() { finished.wait() }

    private func expire() {
        let group = state.withLock { state -> OwnedProcessGroup? in
            guard !state.announced, let group = state.group else { return nil }
            state.timedOut = true
            return group
        }
        // The lease itself serializes signals against reaping. Call outside the state lock: signal failures announce through this process owner.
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

/// Register before checking identity so an exit between observation and parking cannot be lost.
enum ProcessExitObservation {
    static func wait(pid: pid_t, isCurrent: () throws -> Bool = { true }) throws {
        guard pid > 0 else { throw POSIXError(.EINVAL) }
        guard let descriptor = OwnedFD(raw: kqueue()) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard fcntl(descriptor.raw, F_SETFD, FD_CLOEXEC) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var registration = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC),
                                  flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT | EV_RECEIPT),
                                  fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        var event = kevent()
        let registered = kevent(descriptor.raw, &registration, 1, &event, 1, nil)
        guard registered >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard registered == 1, event.flags & UInt16(EV_ERROR) != 0 else {
            throw NSError(domain: "NativeAgent.ProcessExit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The kernel did not acknowledge the process-exit observation."])
        }
        if event.data == Int(ESRCH) { return }
        guard event.data == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: event.data) }
        guard try isCurrent() else { return }
        var observed: Int32
        repeat { observed = kevent(descriptor.raw, nil, 0, &event, 1, nil) }
        while observed == -1 && errno == EINTR
        guard observed >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard observed == 1, event.filter == Int16(EVFILT_PROC), event.ident == UInt(pid),
              event.fflags & UInt32(NOTE_EXIT) != 0, event.flags & UInt16(EV_ERROR) == 0 else {
            throw NSError(domain: "NativeAgent.ProcessExit", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The kernel returned an invalid process-exit event."])
        }
    }
}
