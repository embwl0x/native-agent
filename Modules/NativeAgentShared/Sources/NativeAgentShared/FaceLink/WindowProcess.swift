#if os(macOS)
import Darwin
import Dispatch
import Foundation
// Blueprint: | `WindowProcess.swift` | `WindowProcess`: a window's process as the system tells of it: the windows that already stand, this user's own running this app's window executable under the path a body started it by (a bundle renamed or removed since keeps it; one opened by hand lacks the body's mark and is none) with no body left or with the body asked about; asking one to land its files and go, and its end |

public struct WindowProcess: Sendable, Hashable {
    public static let mark = "-NativeAgentWindow"
    public let pid: Int32

    public init(pid: Int32) { self.pid = pid }

    public static func executable(in app: URL) -> URL {
        app.appendingPathComponent("Contents/Helpers/NativeAgentFace.app/Contents/MacOS/NativeAgentFace")
    }

    public static func standing(from executable: URL, under body: Int32) -> [WindowProcess] {
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = unsafe Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        let own = getpid(), user = getuid(), path = executable.standardizedFileURL.path
        return pids.prefix(max(0, count)).filter { pid in
            guard pid > 1, pid != own else { return false }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == user,
                  info.pbi_ppid == 1 || info.pbi_ppid == UInt32(body) else { return false }
            return isWindow(pid, startedFrom: path)
        }.map(WindowProcess.init)
    }

    private static func isWindow(_ pid: Int32, startedFrom path: String) -> Bool {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard unsafe sysctl(&query, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return false }
        var held = [UInt8](repeating: 0, count: size)
        guard unsafe sysctl(&query, 3, &held, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return false }
        let words = held[MemoryLayout<Int32>.size..<min(size, held.count)].split(separator: 0).prefix(3).map { String(decoding: $0, as: UTF8.self) }
        guard let started = words.first, words.last == mark else { return false }
        return URL(fileURLWithPath: started).standardizedFileURL.path == path
    }

    public func leave() { _ = kill(pid, SIGTERM) }

    public func gone() async {
        let (life, end) = AsyncStream<Void>.makeStream()
        let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .userInteractive))
        watch.setEventHandler { end.finish() }
        watch.resume()
        if kill(pid, 0) != 0 { end.finish() }
        for await _ in life {}
        watch.cancel()
    }
}
#endif
