// Blueprint: | `MacKeyFront.swift` | `MacKeyFront`: the app the keys go to, the workspace's front app or a system panel raised above the windows that holds the keyboard (Spotlight, an open menu-bar panel) |
import AppKit
import ApplicationServices
import NativeAgentCore

enum MacKeyFront {
    static func app() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        let holder: pid_t? = MacAXExecutionLane.sync {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.2)
            var raw: CFTypeRef?
            guard unsafe AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            var pid: pid_t = 0
            return AXUIElementGetPid(raw as! AXUIElement, &pid) == .success ? pid : nil
        }
        guard let holder, holder != front?.processIdentifier, !PersonOnlyWindows.isOwnProcess(holder),
              let app = NSRunningApplication(processIdentifier: holder), !app.isTerminated,
              app.activationPolicy != .regular, raised(holder) else { return front }
        return app
    }

    private static func raised(_ pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid, ((window[kCGWindowLayer as String] as? Int) ?? 0) > 0,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { return false }
            return bounds.height > 40
        }
    }
}
