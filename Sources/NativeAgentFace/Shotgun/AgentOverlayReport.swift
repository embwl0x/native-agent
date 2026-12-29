import NativeAgentShared
import AppKit

// Blueprint: | `AgentOverlayReport.swift` | `AgentOverlayReport`: the pointer and mark share one click-through panel design and report visible windows as one set, so the body excludes them from captures and obstruction |

@MainActor
enum AgentOverlayReport {
    private static var shown: [ObjectIdentifier: Int] = [:]
    private static var sent: Set<Int>?
    private static var tail: Task<Void, Error>?

    static func panel(size: NSSize) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.sharingType = .readOnly
        return panel
    }

    static func note(_ owner: AnyObject, panel: NSWindow?) async throws {
        let id = ObjectIdentifier(owner)
        if let panel, panel.isVisible { shown[id] = panel.windowNumber } else { shown[id] = nil }
        let previous = tail
        let report = Task { @MainActor in
            _ = await previous?.result
            let numbers = Set(shown.values)
            guard numbers != sent else { return }
            guard let appModel = ApplicationLifetime.shared.appModel else { throw FaceWireError.disconnected }
            try await appModel.client.act(.reportOverlayWindows(numbers: numbers.sorted())).checkedAcknowledgement()
            sent = numbers
        }
        tail = report
        try await report.value
    }

    static func forget(_ owner: AnyObject) {
        shown[ObjectIdentifier(owner)] = nil
        sent = nil
    }
}
