import Foundation
#if os(macOS)
import AppKit
import CoreGraphics
import Darwin
#endif
// Blueprint: | `NativePersonInput.swift` | Shared user-input provenance for body input, renderer hand-back controls and what a press or key on screen may take in the user's hand |

public enum NativePersonInput {
    #if os(macOS)
    public static func isPerson(_ event: CGEvent) -> Bool {
        let pid = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        if pid == 0 { return true }
        guard pid != getpid() else { return false }
        var name = [UInt8](repeating: 0, count: 64)
        let length = unsafe proc_name(pid, &name, UInt32(name.count))
        return length > 0 && String(decoding: name.prefix(Int(length)), as: UTF8.self) == "WindowServer"
    }

    @MainActor public static var currentActivation: Bool {
        guard let event = NSApp.currentEvent, [.leftMouseUp, .keyDown].contains(event.type), let input = event.cgEvent else { return false }
        return isPerson(input)
    }

    private static let presses: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .keyDown]

    @MainActor public static func isPress(_ event: NSEvent?) -> Bool {
        guard let event, presses.contains(event.type), let input = event.cgEvent else { return false }
        return isPerson(input)
    }

    @MainActor public static var isPressing: Bool { isPress(NSApp.currentEvent) }
    #else
    @MainActor public static var isPressing: Bool { true }
    #endif
}
