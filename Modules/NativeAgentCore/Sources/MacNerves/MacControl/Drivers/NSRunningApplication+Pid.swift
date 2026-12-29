import AppKit
import Darwin
// Blueprint: | `NSRunningApplication+Pid.swift` | The process that runs an app, found by its identity when macOS reports none for an app it relaunched |

extension NSRunningApplication {
    public var pid: pid_t {
        guard processIdentifier <= 0, let name = executableURL?.lastPathComponent else { return processIdentifier }
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = unsafe Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(max(0, count)).first { pid in
            let length = unsafe proc_pidpath(pid, &buffer, UInt32(buffer.count))
            return length > 0 && String(decoding: buffer.prefix(Int(length)), as: UTF8.self).hasSuffix("/" + name)
                && NSRunningApplication(processIdentifier: pid) == self
        } ?? processIdentifier
    }
}
