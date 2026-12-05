import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AppToolExecutor+BrowserSetup.swift` | Chrome status and platform runner |

extension AppToolExecutor {
    public static func providerAlias(for name: String) -> String {
        name.replacingOccurrences(of: ".", with: "_")
    }

    public static func defaultBrowserActionRunner(
        actionId: String,
        dryRun: Bool,
        input: [String: JSONValue],
        chrome: @Sendable () -> ChromeControlRuntime,
        motorActionObserver: @Sendable (MotorActionReadModel) async -> Void,
        platform: BrowserToolPlatformPort, dataRoot: URL, turn: Turn, execution: AppActionExecution
    ) async throws -> JSONValue {
        let context = execution.macOperation(dataRoot: dataRoot)
        if actionId == "browser.chrome_reload_extension" {
            if dryRun {
                let status = await chrome().setupConnectionStatus(context: context)
                return .object(status.diagnostics.merging(["dry_run": .bool(true)]) { _, new in new })
            }
            return try await chrome().reloadExtension(source: execution.senseAct ? .verb : .manual, turn: turn, context: context)
        }
        if actionId == "browser.chrome_status" || actionId == "browser.chrome_setup" {
            if actionId == "browser.chrome_status" {
                var tabs = await chrome().conversationTabStatus(turn.verifiedSessionID)
                tabs.merge(await chrome().setupConnectionStatus(context: context).diagnostics) { current, _ in current }
                tabs["note"] = tabs["extension_connected"] == .bool(true)
                    ? .string("The extension is connected. These tabs are the agent's in the NativeAgent group; tabs outside it are the user's own.")
                    : .string("The extension is disconnected. These are the agent's last seen tabs; their current ownership is unverified.")
                return .object(tabs)
            }
            var result: [String: JSONValue] = [:]
            if actionId == "browser.chrome_setup", !dryRun {
                let setup = try await platform.setUpChrome()
                result["folder"] = setup.folder.map { .string($0.path) } ?? .null
                result["message"] = .string(setup.message)
            }
            let status = await chrome().setupConnectionStatus(context: context)
            result.merge(chromeSetupStatusJSON(state: status.state, enabled: status.enabled)) { _, new in new }
            result.merge(status.diagnostics) { _, new in new }
            result.merge(await chrome().conversationTabStatus(turn.verifiedSessionID)) { _, new in new }
            result["dry_run"] = .bool(dryRun)
            return .object(result)
        }
        if actionId.hasPrefix("browser.chrome_") {
            guard !dryRun else {
                return .object(["status": .string("dry_run"), "action": .string(actionId)])
            }
            return try await runChromeControlTool(actionId: actionId, input: input, chrome: chrome,
                motorActionObserver: motorActionObserver, turn: turn, context: context, execution: execution)
        }
        if actionId == "browser.status" {
            return try await platform.readStatus()
        }
        return try await platform.runNativeAction(actionId, dryRun, input, turn, execution)
    }

    public static func chromeSetupStatusJSON(state: ChromeControlConnectionState, enabled: Bool) -> [String: JSONValue] {
        let connection: String
        switch state {
        case .connected: connection = "connected"
        case .disconnected: connection = "previously_connected"
        case .extensionNotLoaded: connection = "not_yet_connected"
        }
        return [
            "next": state == .extensionNotLoaded ? .string("app chrome.setup") : .null,
            "connection": .string(connection),
            "connected": .bool(state == .connected),
            "chrome_control_enabled": .bool(enabled),
            "status_note": .string("""
                Only a live connection confirms availability. A prepared folder or previous connection does not prove the extension is currently loaded. \
                Trust and macOS grants still apply.
                """),
        ]
    }
}
