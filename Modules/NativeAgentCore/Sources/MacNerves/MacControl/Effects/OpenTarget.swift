import AppKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OpenTarget.swift` | Open a resolved URL and retain its workspace receipt |

public struct OpenTarget: Sendable {
    public init() {}

    public func requestOpen(_ url: URL, background: Bool, context: MacOperationContext) async throws -> [String: JSONValue] {
        return try await Self.requestOpenOnMain(url, background: background, context: context)
    }

    @MainActor
    private static func requestOpenOnMain(_ url: URL, background: Bool, context: MacOperationContext) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        guard (background ? context.driver?.allowsBackgroundEmission(context: context) : context.driver?.allowsForeground(context: context)) == true else {
            throw MacControlError.appControlFailed(MacAttentionSessionStore.driverRefusal(context: context))
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        let app = try await workspaceOpen(url, configuration: configuration, application: false, budget: context.waitBudget)
        context.driver?.noteDelivered(to: app.processIdentifier)
        return [
            "matched_name": app.localizedName.map(JSONValue.string) ?? .null,
            "bundle_identifier": app.bundleIdentifier.map(JSONValue.string) ?? .null,
            "process_identifier": .int(Int64(app.processIdentifier)),
        ]
    }

    @MainActor
    static func workspaceOpen(_ url: URL, configuration: NSWorkspace.OpenConfiguration, application: Bool,
                              budget: OperationWaitBudget) async throws -> NSRunningApplication {
        let budget = budget.capped(seconds: Double(MacControl.operationTimeoutSeconds(action: "go", body: [:])))
        let target = url.isFileURL ? url.lastPathComponent : url.host ?? url.scheme ?? "the URL"
        guard !budget.expired else {
            throw ToolFailureError("The deadline passed before requesting that Launch Services open \(target).",
                effects: .none, owner: "macOS Launch Services", status: .timeout)
        }
        let completion = ContinuationOnce<(app: NSRunningApplication?, error: Error?)?>()
        let done: @Sendable (NSRunningApplication?, Error?) -> Void = { app, error in completion.resume((app, error)) }
        if application {
            NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: done)
        } else {
            NSWorkspace.shared.open(url, configuration: configuration, completionHandler: done)
        }
        let reply = await completion.wait(budget: budget, cancellingWith: nil)
        if let error = reply?.error { throw error }
        guard let app = reply?.app else {
            throw ToolFailureError("Launch Services did not confirm opening \(target) after the request was sent. Inspect the app before trying again.",
                effects: .unknown, owner: "macOS Launch Services", status: budget.expired ? .timeout : Task.isCancelled ? .cancelled : .failed)
        }
        return app
    }
}
