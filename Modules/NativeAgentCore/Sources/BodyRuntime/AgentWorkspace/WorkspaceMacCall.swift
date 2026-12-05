import Foundation
import AppKit
import NativeAgentCore
import PersistenceCore
// Blueprint: | `WorkspaceMacCall.swift` | Refuse workspace reads of the agent's own app and supply the receipt |

/// Workspace calls refuse the agent's own app pages at execution time.
public enum WorkspaceMacCall {

    public static let refusal: JSONValue = .object(["ok": .bool(false), "status": .string("unavailable"), "error": .string("own_app"),
        "detail": .string("That's my own app; home does not read it or its chat. Name another app: mac.look <app>.")])
}

extension AgentScreen {
    package static func ownAppRefusal(tool: String, input: [String: JSONValue]) async -> JSONValue? {
        if tool == "app" {
            let page: String = if case .string(let text)? = input["page"] { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } else { "" }
            let script: Bool = if case .string(let text)? = input["script"] { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } else { false }
            return script || page == "current" || page.hasPrefix("chat") ? WorkspaceMacCall.refusal : nil
        }
        guard ["screen", "go", "act"].contains(tool) else { return nil }
        let value = tool == "go" ? input["name"] : input["app"]
        let named: String? = if case .string(let text)? = value, !text.trimmingCharacters(in: .whitespaces).isEmpty { text } else { nil }
        var own = false
        if let named {
            let normalized = named.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let wanted = normalized.hasSuffix(".app") ? String(normalized.dropLast(4)) : normalized
            own = await MainActor.run {
                NSWorkspace.shared.runningApplications.contains { app in
                    PersonOnlyWindows.isOwnProcess(app.processIdentifier)
                        && [app.localizedName, app.bundleIdentifier, app.executableURL?.lastPathComponent]
                            .compactMap { $0?.lowercased() }.contains(wanted)
                }
            }
        } else if tool != "go" {
            own = await MainActor.run { PersonOnlyWindows.isOwnProcess(NSWorkspace.shared.frontmostApplication?.processIdentifier) }
        }
        return own ? WorkspaceMacCall.refusal : nil
    }
}
