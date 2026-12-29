import Foundation
import Darwin
import Synchronization
@unsafe @preconcurrency import Dispatch
// Blueprint: | `OwnedProcessGroup.swift` | Hold, terminate and reap an owned process group |

public final class OwnedProcessGroup: Sendable {
    public let pid: Int32
    public let identity = UUID()
    private struct UnreapedLeader: ~Copyable, Sendable {
        let pid: pid_t
        func signal(_ value: Int32) -> Int32 { killpg(pid, value) }
        consuming func reap(error: inout Int32) -> Self? {
            var status: Int32 = 0
            var result: pid_t
            repeat { result = unsafe waitpid(pid, &status, 0) } while result == -1 && errno == EINTR
            if result == pid { return nil }
            error = errno
            return self
        }
    }
    private struct State: ~Copyable {
        var leader: UnreapedLeader?
        var exitStatus: Int32?
        var exitedBySignal = false
        var signalled = false
        var stopObservationStarted = false
        var error: String?
        var onFailure: (@Sendable () -> Void)?
        var onReaped: (@Sendable () -> Void)?
    }
    private let state: Mutex<State>
    public var onFailure: (@Sendable () -> Void)? {
        get { state.withLock { $0.onFailure } }
        set { state.withLock { $0.onFailure = newValue } }
    }
    public func whenReaped(_ told: @escaping @Sendable () -> Void) {
        let gone = state.withLock { state in
            if state.leader != nil { state.onReaped = told }
            return state.leader == nil
        }
        if gone { told() }
    }
    private static let registry = Mutex<[Int32: OwnedProcessGroup]>([:])
    public var failure: String? { state.withLock { $0.error } }
    public var terminationRequested: Bool { state.withLock { $0.signalled } }
    var leaderExitStatus: Int32? { state.withLock { $0.exitStatus } }
    var leaderTermination: ManagedProcess.Termination? {
        state.withLock { state -> ManagedProcess.Termination? in
            guard let status = state.exitStatus else { return nil }
            return state.exitedBySignal ? .signaled(status) : .exited(status)
        }
    }
    private init(pid: Int32) { self.pid = pid; state = Mutex(State(leader: UnreapedLeader(pid: pid))) }
    public static func owner(_ pid: Int32) -> OwnedProcessGroup? { registry.withLock { $0[pid] } }

    public static func spawn(executable: String, arguments: [String], directory: URL?,
                             environment: [String: String], input: Any?, output: Any?, errors: Any?,
                             qualityOfService: ManagedProcess.Priority? = nil,
                             directoryDescriptor: Int32? = nil,
                             inheritedDescriptor: (source: Int32, target: Int32)? = nil) throws -> OwnedProcessGroup {
        guard !executable.isEmpty, !executable.contains("\0"),
              arguments.allSatisfy({ !$0.contains("\0") }),
              directory.map({ !$0.path.contains("\0") }) != false,
              environment.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=")
                  && !$0.key.contains("\0") && !$0.value.contains("\0") }) else { throw POSIXError(.EINVAL) }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        func checked(_ code: Int32) throws {
            guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        try checked(unsafe posix_spawn_file_actions_init(&actions))
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }
        try checked(unsafe posix_spawnattr_init(&attributes))
        defer { unsafe posix_spawnattr_destroy(&attributes) }
        try checked(unsafe posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        try checked(unsafe posix_spawnattr_setpgroup(&attributes, 0))
        if let qualityOfService {
            let qos: qos_class_t = qualityOfService == .utility ? QOS_CLASS_UTILITY : QOS_CLASS_BACKGROUND
            try checked(unsafe posix_spawnattr_set_qos_class_np(&attributes, qos))
        }
        guard directory == nil || directoryDescriptor == nil else { throw POSIXError(.EINVAL) }
        if let directoryDescriptor {
            guard directoryDescriptor >= 0 else { throw POSIXError(.EBADF) }
            try checked(unsafe posix_spawn_file_actions_addfchdir(&actions, directoryDescriptor))
        }
        if let directory { try checked(unsafe posix_spawn_file_actions_addchdir(&actions, directory.path)) }
        for (value, target) in [(input, STDIN_FILENO), (output, STDOUT_FILENO), (errors, STDERR_FILENO)] {
            guard let value else {
                try checked(unsafe posix_spawn_file_actions_addinherit_np(&actions, target))
                continue
            }
            let descriptor: Int32
            if let pipe = value as? Pipe {
                descriptor = target == STDIN_FILENO ? pipe.fileHandleForReading.fileDescriptor : pipe.fileHandleForWriting.fileDescriptor
            } else if let handle = value as? FileHandle { descriptor = handle.fileDescriptor }
            else { throw POSIXError(.EINVAL) }
            if descriptor < 0, (value as? FileHandle) === FileHandle.nullDevice {
                try checked(unsafe posix_spawn_file_actions_addopen(&actions, target, "/dev/null",
                    target == STDIN_FILENO ? O_RDONLY : O_WRONLY, 0))
                continue
            }
            try checked(unsafe posix_spawn_file_actions_adddup2(&actions, descriptor, target))
        }
        var inherited: Int32 = -1
        defer { if inherited >= 0 { _ = Darwin.close(inherited) } }
        if let inheritedDescriptor {
            guard inheritedDescriptor.source >= 0, inheritedDescriptor.target > STDERR_FILENO,
                  inheritedDescriptor.target < Int32.max else { throw POSIXError(.EINVAL) }
            inherited = fcntl(inheritedDescriptor.source, F_DUPFD, inheritedDescriptor.target + 1)
            guard inherited >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try checked(unsafe posix_spawn_file_actions_adddup2(&actions, inherited, inheritedDescriptor.target))
        }
        let argv = unsafe ([executable] + arguments).map { unsafe strdup($0) }
        let envp = unsafe environment.sorted { $0.key < $1.key }.map { unsafe strdup("\($0.key)=\($0.value)") }
        defer { unsafe argv.forEach { unsafe free($0) }; unsafe envp.forEach { unsafe free($0) } }
        guard unsafe argv.allSatisfy({ unsafe $0 != nil }), unsafe envp.allSatisfy({ unsafe $0 != nil }) else { throw POSIXError(.ENOMEM) }
        let args = unsafe argv + [nil], env = unsafe envp + [nil]
        var pid: pid_t = 0
        let result = args.withUnsafeBufferPointer { args in
            env.withUnsafeBufferPointer { env in
                guard let arguments = args.baseAddress, let environment = env.baseAddress else { return EINVAL }
                return unsafe posix_spawn(&pid, executable, &actions, &attributes, arguments, environment)
            }
        }
        try checked(result)
        let owner = OwnedProcessGroup(pid: pid)
        registry.withLock { $0[pid] = owner }
        return owner
    }

    @discardableResult public func send(_ signal: Int32) -> Bool {
        checked { state in
            guard let result = state.leader?.signal(signal) else { return nil }
            if signal != 0 { state.signalled = true }
            guard result != 0 else { return nil }
            let refusal = errno
            if refusal == ESRCH { return nil }
            if refusal == EPERM {
                do { if try !hasLiveGroupMembers() { return nil } }
                catch {
                    return "Process group \(pid) termination could not be verified: \(error.localizedDescription). The waitable leader remains owned."
                }
            }
            return """
                Process group \(pid) signal \(signal) failed: \(POSIXError(POSIXErrorCode(rawValue: refusal) ?? .EIO).localizedDescription). Termination is \
                incomplete; do not repeat its work.
                """
        }
    }

    @discardableResult private func checked(_ operation: (inout State) -> String?) -> Bool {
        let (ok, announce) = state.withLock { state -> (Bool, (@Sendable () -> Void)?) in
            guard let detail = operation(&state) else { return (true, nil) }
            if state.error == nil { state.error = detail }
            return (false, state.onFailure)
        }
        announce?()
        return ok
    }

    public func recordFailure(_ detail: String) { checked { _ in detail } }

    public func closeExitedGroup() -> Bool {
        guard send(SIGKILL), verifyStoppedGroup() else { return false }
        do { try recordLeaderExit() }
        catch {
            recordFailure(error.localizedDescription)
            return false
        }
        return true
    }

    public func observeStop() {
        let start = state.withLock { state in
            guard !state.stopObservationStarted, state.leader != nil else { return false }
            state.stopObservationStarted = true
            return true
        }
        guard start else { return }
        DispatchQueue.global(qos: .utility).async { [self] in _ = verifyStoppedGroup() }
    }

    private func verifyStoppedGroup() -> Bool {
        do {
            while true {
                let members = try state.withLock { state -> [GroupMember] in
                    if state.leader == nil { return [] }
                    return try liveGroupMembers()
                }
                if members.isEmpty { return true }
                for member in members {
                    try ProcessExitObservation.wait(pid: member.pid) {
                        try self.isCurrent(member)
                    }
                }
            }
        } catch {
            recordFailure("Process group \(pid) termination could not be verified: \(error.localizedDescription). The waitable leader remains owned.")
            return false
        }
    }

    public func callLife(what: String) -> CallLife {
        CallLife(what: what) { [self] in
            state.withLock { state -> CallLife.Answer in
                guard state.leader != nil else { return .dead("\(what) has exited") }
                do {
                    return try liveGroupMembers().isEmpty ? .dead("\(what) has exited") : .alive
                } catch {
                    return .unknown
                }
            }
        }
    }

    private func hasLiveGroupMembers() throws(POSIXError) -> Bool {
        try !liveGroupMembers().isEmpty
    }

    private struct GroupMember {
        let pid: pid_t
        let startedSeconds: UInt64
        let startedMicroseconds: UInt64
    }

    private func isCurrent(_ member: GroupMember) throws(NSError) -> Bool {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        let read = unsafe proc_pidinfo(member.pid, PROC_PIDTBSDINFO, 0, &info, expected)
        if read == 0, errno == ESRCH { return false }
        guard read == expected else {
            throw NSError(domain: "NativeAgent.ProcessExit", code: 3, userInfo: [NSLocalizedDescriptionKey:
                "Could not inspect process \(member.pid): proc_pidinfo returned \(read) of \(expected) bytes (errno \(errno))."])
        }
        return info.pbi_pgid == UInt32(pid) && info.pbi_status != UInt32(SZOMB)
            && info.pbi_start_tvsec == member.startedSeconds && info.pbi_start_tvusec == member.startedMicroseconds
    }

    private func liveGroupMembers() throws(POSIXError) -> [GroupMember] {
        var capacity = 16
        while capacity <= 16_384 {
            var pids = [pid_t](repeating: 0, count: capacity)
            errno = 0
            let used = unsafe proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pid), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
            guard used > 0, used % Int32(MemoryLayout<pid_t>.stride) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if Int(used) >= pids.count * MemoryLayout<pid_t>.stride { capacity *= 2; continue }
            var members: [GroupMember] = []
            for member in pids.prefix(Int(used) / MemoryLayout<pid_t>.stride) where member > 0 {
                var info = proc_bsdinfo()
                let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
                errno = 0
                let read = unsafe proc_pidinfo(member, PROC_PIDTBSDINFO, 0, &info, expected)
                if read == 0, errno == ESRCH { continue }
                guard read == expected else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard info.pbi_pgid == UInt32(pid) else { continue }
                if info.pbi_status != UInt32(SZOMB) {
                    members.append(GroupMember(pid: member, startedSeconds: info.pbi_start_tvsec,
                                               startedMicroseconds: info.pbi_start_tvusec))
                }
            }
            return members
        }
        throw POSIXError(.EOVERFLOW)
    }

    func waitForLeaderExit() throws {
        try ProcessExitObservation.wait(pid: pid) { self.state.withLock { $0.leader != nil && $0.exitStatus == nil } }
        try recordLeaderExit()
    }

    private func recordLeaderExit() throws {
        try state.withLock { state in
            guard state.exitStatus == nil else { return }
            var info = unsafe siginfo_t()
            var observed: Int32
            repeat { observed = unsafe waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) }
            while observed == -1 && errno == EINTR
            guard observed == 0 else {
                let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription
                throw NSError(domain: "NativeAgent.ProcessExit", code: 4, userInfo: [NSLocalizedDescriptionKey:
                    "Process group leader \(pid) exit read failed: \(cause). It remains owned."])
            }
            guard unsafe info.si_pid == pid,
                  unsafe info.si_code == CLD_EXITED || info.si_code == CLD_KILLED || info.si_code == CLD_DUMPED else {
                throw NSError(domain: "NativeAgent.ProcessExit", code: 5, userInfo: [NSLocalizedDescriptionKey:
                    "Process group leader \(pid) has no checked exit observation. It remains owned."])
            }
            state.exitStatus = unsafe info.si_status
            state.exitedBySignal = unsafe info.si_code != CLD_EXITED
        }
    }

    public func reapExitedLeader() {
        checked { state in
            guard state.leader != nil else { return nil }
            guard state.exitStatus != nil else {
                return "Process group leader \(pid) has no checked exit observation. It remains owned."
            }
            var code: Int32 = 0
            let owned = state.leader.take()!
            state.leader = owned.reap(error: &code)
            guard state.leader == nil else {
                let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
                return "Process group leader \(pid) could not be reaped: \(cause)"
            }
            Self.registry.withLock { if $0[pid] === self { $0[pid] = nil } }
            return nil
        }
        state.withLock { $0.leader == nil ? $0.onReaped.take() : nil }?()
    }
}
