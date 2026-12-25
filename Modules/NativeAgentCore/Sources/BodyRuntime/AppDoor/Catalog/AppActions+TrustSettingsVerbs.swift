import Foundation
import NativeAgentCore
// Blueprint: | `AppActions+TrustSettingsVerbs.swift` | The verbs Trust's and Settings' rows call beyond `setting.set` and the existing backup, history and grant verbs: the Mac's own buttons, each the user's lever where it needs the user at the Mac |

extension AppActions {
    static var trustSettingsInboxVerbs: [AppAction] {
        get throws {
            let foreground = "it runs in the foreground on this Mac for the user at it"
            return [
                AppAction("trust.refresh_privacy", "trust", "Read what macOS allows again (Trust's privacy item reads the inventory)", answers: HostWords.self, tool: "upkeep",
                          input: verb("trust_refresh_privacy"), read: true),
                AppAction("trust.authorize_safe", "trust", "Start Trust again at Safe; keeps the damaged policy", answers: HostWords.self, owner: .person(
                              "it rewrites the saved authority every judgment reads; the user does it on Trust", asks: false,
                                  name: "Authorizing Safe after a damaged Trust policy"),
                          tool: "upkeep", input: verb("trust_authorize_safe")),
                AppAction("trust.check_mail", "trust", "Check Mail access on this Mac", answers: HostWords.self, owner: .person(
                              "it enters Mail, which can raise macOS's Automation prompt; " + foreground, name: "Checking Mail access"),
                          tool: "upkeep", input: verb("trust_check_mail")),
                AppAction("trust.ask_grant", "trust", "Ask macOS for permissions; these grants", [.required("targets", .list)], answers: ApprovalCard.self, owner: .person(
                              "it puts macOS's permission prompts in front of the user, and only the user answers them; " + foreground,
                              instead: "permissions.request raises the user's permission card", name: "Raising macOS's permission prompts"),
                          tool: "upkeep", input: verb("trust_ask_grant")),
                AppAction("trust.grant_settings", "trust", "Open System Settings at a permission", [.required("target")], answers: HostWords.self, subject: ["target"], owner: .person(
                              "it opens System Settings; " + foreground, name: "Opening System Settings at a permission"),
                          tool: "upkeep", input: verb("trust_grant_settings")),
                AppAction("trust.test_notification", "trust", "Send a test notification", answers: HostWords.self, owner: .person(
                              "it tests Mac control's notification, which can raise macOS's prompt; " + foreground,
                                  name: "Sending a Mac control test notification"),
                          tool: "upkeep", input: verb("trust_test_notification")),
                AppAction("trust.workbench", "trust", "Open the Mac control page", answers: HostWords.self, owner: .person(
                              "it opens a window of freeform Mac commands; " + foreground, name: "Opening the Mac control workbench"),
                          tool: "upkeep", input: verb("trust_workbench")),
                AppAction("trust.exclude_app", "trust", "Choose an app to exclude from activity capture and delete its history", answers: HostChange.self, owner: .person(
                              "the user chooses the app and confirms the deletion; " + foreground, asks: false,
                                  name: "Excluding an app from activity capture"),
                          irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall],
                          tool: "upkeep", input: verb("trust_exclude_app")),
                AppAction("settings.update", "settings", "Open the software update control", answers: HostWords.self, owner: .person(
                              "it opens the updater's window to review and install; " + foreground,
                              instead: "app.check_updates reads whether one is out", name: "Opening the updater"),
                          tool: "upkeep", input: verb("settings_update")),
                AppAction("settings.data_limits", "settings", "Open the page on data limits", answers: HostWords.self, owner: .person(
                              "it opens a document window; " + foreground,
                              instead: "files.read {\"path\":\"" + (Bundle.main.resourceURL?.appendingPathComponent("docs/data-bounds.md").path ?? "docs/data-bounds.md")
                                  + "\"} reads what the app keeps and for how long", name: "Opening the data-limits reference"),
                          tool: "upkeep", input: verb("settings_data_limits")),
                AppAction("settings.copy_build_identity", "settings", "Copy the app's version details; the running build identity", answers: HostWords.self, owner: .person(
                              "it replaces the clipboard; " + foreground, name: "Copying the build identity"),
                          tool: "upkeep", input: verb("settings_copy_build_identity")),
                AppAction("settings.default_look", "settings", "Go back to the default look", answers: HostWords.self, owner: .person(
                              "it changes how the user's window looks", instead: "setting.set on settings.dark_mode and settings.haze_color sets each",
                              name: "Going back to the default look"),
                          tool: "upkeep", input: verb("settings_default_look")),
            ]
        }
    }
}
