import Darwin
import Foundation
// Blueprint: | `PhoneLaunch.swift` | When this process began, for the time to its first drawn conversation: the system's own start, or the app's first line when the system warmed the process before it was opened |

@MainActor enum PhoneLaunch {
    static var hasPainted = false
    private static let opened = Date.now

    static func began() { _ = opened }

    static var elapsed: TimeInterval { Date.now.timeIntervalSince(started) }

    private static var started: Date {
        guard ProcessInfo.processInfo.environment["ActivePrewarm"] != "1" else { return opened }
        var facts = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &facts, &size, nil, 0) == 0 else { return opened }
        let start = facts.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }
}
