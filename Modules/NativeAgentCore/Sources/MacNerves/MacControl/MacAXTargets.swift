import Darwin
import NativeAgentCore
import Synchronization
// Blueprint: | `MacAXTargets.swift` | Own AX process wait targets and renderer readiness |

/// The apps one Mac operation's Accessibility messages go to. While Accessibility holds the operation, they are what it waits on: alive
/// while any of those processes runs, however hung (shown as waiting; Stop ends it); dead only when every one of them has quit.
final class MacAXTargets: Sendable {
    private let apps = Mutex([pid_t: String]())
    /// Apps whose renderer this operation already found ready: preparation answers once per app per operation, not once per message.
    private let readyRenderers = Mutex(Set<pid_t>())

    func rendererReady(_ pid: pid_t) -> Bool { readyRenderers.withLock { $0.contains(pid) } }
    func noteRendererReady(_ pid: pid_t) { readyRenderers.withLock { _ = $0.insert(pid) } }

    func note(_ pid: pid_t) {
        guard pid > 0, apps.withLock({ $0[pid] == nil }) else { return }
        var buffer = [CChar](repeating: 0, count: 256)
        let named = proc_name(pid, &buffer, UInt32(buffer.count)) > 0
            ? buffer.withUnsafeBufferPointer { unsafe String(cString: $0.baseAddress!) } : "process \(pid)"
        apps.withLock { $0[pid] = named }
    }

    var life: CallLife {
        CallLife(what: "the app Accessibility is reaching") { [self] in
            let noted = apps.withLock { $0 }
            guard !noted.isEmpty else { return .unknown }
            if noted.keys.contains(where: { kill($0, 0) == 0 || errno == EPERM }) { return .alive }
            return .dead("\(noted.values.sorted().joined(separator: ", ")) has quit")
        }
    }
}
