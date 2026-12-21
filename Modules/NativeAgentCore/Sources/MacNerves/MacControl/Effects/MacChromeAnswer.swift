// Blueprint: | `MacChromeAnswer.swift` | `MacChromeAnswer`: what a click on the menu bar or the Dock brought, read from the screen's windows and the app in front: an app come forward, a window back on screen, a menu or panel opened or closed, Mission Control closed |
import AppKit

struct MacChromeAnswer: Sendable {
    let front: pid_t?
    let windows: [MacVisualWindowRecord]

    static func read() -> MacChromeAnswer {
        MacChromeAnswer(front: MacKeyFront.app()?.processIdentifier, windows: SystemMacVisualObstructionProbe.windows())
    }

    static let frontEnding = " is in front now."

    func change(to now: MacChromeAnswer) -> String? {
        if let pid = now.front, pid != front {
            return (NSRunningApplication(processIdentifier: pid)?.localizedName ?? "Another app") + Self.frontEnding
        }
        let before = Set(windows.map(\.number)), after = Set(now.windows.map(\.number))
        func answers(_ window: MacVisualWindowRecord) -> Bool {
            window.frame.w > 40 && window.frame.h > 40 && !SystemMacVisualObstructionProbe.isSystemChrome(pid: window.ownerPID)
        }
        let appeared = now.windows.filter { !before.contains($0.number) && answers($0) }
        if let window = appeared.first(where: { $0.layer == 0 }) { return "A \(window.ownerName) window is on screen now." }
        if let panel = appeared.first { return "\(panel.ownerName) opened a menu or panel." }
        let display = NSScreen.screens.first.map { $0.frame.width * $0.frame.height } ?? .infinity
        if windows.contains(where: { !after.contains($0.number) && $0.layer > 0 && $0.frame.w * $0.frame.h >= 0.9 * display
            && SystemMacVisualObstructionProbe.isSystemChrome(pid: $0.ownerPID) }) { return "Mission Control closed." }
        if let gone = windows.first(where: { !after.contains($0.number) && answers($0) }) {
            return gone.layer == 0 ? "A \(gone.ownerName) window left the screen." : "\(gone.ownerName)'s menu or panel closed."
        }
        return nil
    }
}
