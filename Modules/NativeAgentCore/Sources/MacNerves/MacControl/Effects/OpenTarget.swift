import AppKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OpenTarget.swift` | Open a URL through its explicitly named handler, a web address through Chrome on a Mac that has it, else the default handler, and retain its workspace receipt |

public struct OpenTarget: Sendable {
    public init() {}

    public func requestOpen(_ url: URL, app: String? = nil, background: Bool, context: MacOperationContext) async throws -> [String: JSONValue] {
        var handler: URL?
        if let app {
            let indexed = await MacApplications.installedApplicationURL(named: app, context: context)
            guard let installed = try indexed.get() else {
                throw ToolFailureError("I couldn't find \(app). Use its exact name, bundle ID or .app path.", effects: .none)
            }
            handler = installed
        } else if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { handler = BrowserConnectionMirror.chrome }
        return try await Self.requestOpenOnMain(url, handler: handler, background: background, context: context)
    }

    @MainActor
    private static func requestOpenOnMain(_ url: URL, handler: URL?, background: Bool, context: MacOperationContext) async throws -> [String: JSONValue] {
        if let handler {
            guard let bundle = Bundle(url: handler)?.bundleIdentifier,
                  NSWorkspace.shared.urlsForApplications(toOpen: url).contains(where: {
                      $0.resolvingSymlinksInPath().standardizedFileURL == handler.resolvingSymlinksInPath().standardizedFileURL
                  }) else {
                throw ToolFailureError("macOS doesn't list \(handler.lastPathComponent) for this destination.", effects: .none)
            }
            if let refusal = MacAppActGate.refusal(bundleID: bundle, context: context) { throw refusal }
        }
        try Task.checkCancellation()
        guard (background ? context.driver?.allowsBackgroundEmission(context: context) : context.driver?.allowsForeground(context: context)) == true else {
            throw MacControlError.appControlFailed(MacAttentionSessionStore.driverRefusal(context: context))
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        let app = try await workspaceOpen(url, configuration: configuration, application: false, handler: handler, budget: context.waitBudget)
        context.driver?.noteDelivered(to: app.pid)
        if let handler, app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL != handler.resolvingSymlinksInPath().standardizedFileURL {
            throw ToolFailureError("I couldn't verify that \(handler.lastPathComponent) received the request.", effects: .unknown)
        }
        return [
            "matched_name": app.localizedName.map(JSONValue.string) ?? .null,
            "bundle_identifier": app.bundleIdentifier.map(JSONValue.string) ?? .null,
            "process_identifier": .int(Int64(app.pid)),
        ]
    }

    @MainActor
    static func workspaceOpen(_ url: URL, configuration: NSWorkspace.OpenConfiguration, application: Bool, handler: URL? = nil,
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
        } else if let handler {
            configuration.allowsRunningApplicationSubstitution = false
            NSWorkspace.shared.open([url], withApplicationAt: handler, configuration: configuration, completionHandler: done)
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
