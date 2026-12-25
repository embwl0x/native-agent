import AppKit
import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization

// Blueprint: | `BrowserConnectionMirror.swift` | `BrowserConnectionMirror`; Which browser web work belongs to: Chrome on a Mac that has it, connected or not, else the Mac's own; the live link, and the one refusal that carries its Reconnect card. nil is unobserved. |

public enum BrowserConnectionMirror {
    private static let value = Mutex<ChromeControlConnectionState?>(nil)

    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
    }
    static func set(_ state: ChromeControlConnectionState) {
        let changed = value.withLock { previous in
            guard previous != state else { return false }
            previous = state
            return true
        }
        if changed { NotificationCenter.default.post(DidChange()) }
    }

    public static var connected: Bool? { value.withLock { $0.map { $0 == .connected } } }

    package static var wasConnected: Bool { value.withLock { $0 == .disconnected } }

    package static var chrome: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") }

    package static var usesChrome: Bool { connected == true || chrome != nil }

    package static let notConnected = "Chrome isn’t connected."

    package static var home: String? {
        if connected == true { return "Chrome connected" }
        if usesChrome { return connected == nil ? nil : "Chrome isn’t connected" }
        return MacApplications.defaultBrowser.map { $0 + " (default)" } ?? "No default browser found"
    }

    package static var guidance: String {
        if usesChrome { return notConnected + " Web work waits for it. A chrome action puts its Reconnect card in the chat." }
        let browser = MacApplications.defaultBrowser.map { " Default: " + $0 + "." } ?? ""
        return "This Mac has no Chrome. Use mac.look and mac.act in the open browser or web.read for a URL." + browser
    }

    package static func refusal(owner: String = "Chrome extension") -> ToolFailureError {
        guard usesChrome else {
            return ToolFailureError(guidance, effects: .none, owner: owner,
                nextCall: ToolFailureError.call("app", ["action": .string("mac.look"),
                    "args": .object(MacApplications.defaultBrowser.map { ["app": .string($0)] } ?? [:])]), recovery: .inspect)
        }
        return ToolFailureError(notConnected, effects: .none, owner: owner,
            nextCall: ToolFailureError.call("app", ["action": .string("card.request"), "args": .object([
                "kind": .string("connector"), "target": .string("chrome"), "why": .string(notConnected)])]),
            code: "chrome_disconnected",
            instruction: "Say Chrome isn’t connected in one plain sentence. The card holds the button. Leave the page for Chrome, not another browser.")
    }

    package static func windowRead(app: String?) -> JSONValue {
        let args: [String: JSONValue] = app.map { ["app": .string($0)] } ?? [:]
        let input: JSONValue = .object(["action": .string("mac.look"), "args": .object(args)])
        return .object(["tool": .string("app"), "input": input])
    }
}
