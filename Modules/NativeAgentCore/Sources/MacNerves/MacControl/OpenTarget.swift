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
        guard (background ? context.driver?.allowsBackgroundEmission(context: context) : context.driver?.allowsEmission(context: context)) == true else {
            throw MacControlError.appControlFailed(MacAttentionSessionStore.driverRefusal(context: context))
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        let app = try await NSWorkspace.shared.open(url, configuration: configuration)
        return [
            "matched_name": app.localizedName.map(JSONValue.string) ?? .null,
            "bundle_identifier": app.bundleIdentifier.map(JSONValue.string) ?? .null,
            "process_identifier": .int(Int64(app.processIdentifier)),
        ]
    }
}
