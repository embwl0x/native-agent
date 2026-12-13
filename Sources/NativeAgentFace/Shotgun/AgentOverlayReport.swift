import NativeAgentShared
import AppKit

// Blueprint: | `AgentOverlayReport.swift` | `AgentOverlayReport`: every visible agent overlay (pointer, mark) reported as one set, so the body excludes them from captures and obstruction |

@MainActor
enum AgentOverlayReport {
    private static var shown: [ObjectIdentifier: Int] = [:]
    private static var sent: Set<Int>?
    private static var tail: Task<Void, Error>?

    static func note(_ owner: AnyObject, panel: NSWindow?) async throws {
        let id = ObjectIdentifier(owner)
        if let panel, panel.isVisible { shown[id] = panel.windowNumber } else { shown[id] = nil }
        let previous = tail
        let report = Task { @MainActor in
            _ = await previous?.result
            let numbers = Set(shown.values)
            guard numbers != sent else { return }
            guard let appModel = ApplicationLifetime.shared.appModel else { throw FaceWireError.disconnected }
            try FaceWindowReply.check(await appModel.client.act(.reportOverlayWindows(numbers: numbers.sorted())))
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
