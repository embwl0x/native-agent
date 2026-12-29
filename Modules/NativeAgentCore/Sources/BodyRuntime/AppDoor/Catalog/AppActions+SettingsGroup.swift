import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+SettingsGroup.swift` | Settings action declarations |

extension AppActions {
    static func settingsGroup() -> [AppAction] {
        [
        AppAction("persona.set", "personality", "Switch the agent's personality", [.required("name")], answers: HostChange.self, screen: true, tool: "interaction_act",
                  input: composer("set_persona"), rename: ["name": "value"]),
        AppAction("app.check_updates", "settings", """
            Check for NativeAgent updates only; macOS uses mac.system_info with check_updates:true, App Store apps use App Store → Updates
            """, answers: HostChange.self, tool: "interaction_act",
                  input: composer("check_updates"), read: true),
        AppAction("layout.read", "settings", """
            Read the window's layout: each surface's blocks in order, hidden and expanded, each view's profile, its version, the previous layout and what every \
            block is
            """, answers: LayoutAnswer.self,
                 tool: "app_page_read", read: true, scope: layoutScope),
        AppAction("layout.write", "settings", """
            Change the window's layout, passing layout.read's version as layout_version and only what changes (a surface's whole block list, a profile, phone); the \
            window follows at once; undo puts the previous one back
            """,
                  [.required("layout", .fromOwner), .required("layout_version")], answers: LayoutWritten.self, tool: "app_setting_set", scope: layoutScope,
                  schema: arguments("app_setting_set", ["layout": SurfaceLayoutStore.writeArgumentSchema, "layout_version": ToolSchema.strSchema()])),
        AppAction("setting.get", "*", """
            Read a setting's current value, kind and accepted choices (app {page} lists ids). phone.settings reads the paired phone's own settings directory \
            while its app is open.
            """, [.required("setting", .thing(SettingEntry.self))], answers: SettingEntry.self, subject: ["setting"],
                 tool: "app_setting_get", read: true, scope: "setting value read get home timezone phone preferences appearance shortcut memory"),
        AppAction("setting.set", "*", "Change a setting", [.required("setting", .thing(SettingEntry.self)), .required("value", .any), .optional("because")], answers: SettingEntry.self, subject: ["setting"],
                  warn: """
                      Inner life and unasked notices: lower anytime, raise only in the user's turn. Other mind settings need no request. \
                      For other settings outside Safe, the user's turn covers all changes, including Full Mac. In other turns below Full Mac, \
                      quote 3+ words from a person or trusted agent here in because, unless restoring your last change. Widenings and \
                      owner_only changes there ask the user on a card.
                      """,
                  tool: "app_setting_set", schema: arguments("app_setting_set", ["setting": ThingArgument.schema(SettingEntry.self), "because": ToolSchema.strSchema(),
                      "value": .object([
                    "description": .string("""
                        Type is this setting's kind; read setting.get {setting} for its current value, kind and accepted values before setting it.
                        To set an unreadable Auto Doctor or Search service value again, pass the new value directly.
                        """)])])),
        AppAction("page.screenshot", "*",
                  """
                      Take a picture of one of my pages (the current page, chat, settings…), drawn offscreen. Not the \
                      Mac screen. Omit tab for the page default. Tab keys by page are knowledge for memories, dreams for personality, \
                      and cognition or inspector for diagnostics.\u{20}
                      """
                  + "item opens one Desk item in the picture as page.show does "
                  + "(desk.4 or its handle; board lets the open item go); the window stays on its page", [.required("page"), .optional("tab"), .optional("height", .integer), .optional("item")], answers: PageShot.self,
                  warn: "saves a PNG and prunes old page captures", tool: "app_page_screenshot", versionExempt: true),
        AppAction("permissions.request", "chat", "Ask for a macOS permission in your own words", [.required("capability"), .required("why"), .optional("mode"), .optional("also_needed", .list)], answers: AlreadyAllowed.self,
            subject: ["capability", "mode"],
                  capabilities: [.safeRead, .toolCall], warn: """
                      capability: privacy:<grant>, grant one of \(SystemPermissionCapability.requestable); Automation for one app: \
                      applescript:<bundle_id>. also_needed: the other grants this same card asks for, in the same forms, so everything still off \
                      is one card. Only the user taps Allow on the Mac; the waiting work continues after the grant.
                      """,
                  tool: "request_interaction", input: ["kind": .string("permission")], rename: ["capability": "target"], folded: true),
        AppAction("card.answer", "chat", "Press a card's own button; its Do: line", [.required("id", .thing(ApprovalCard.self)), .optional("value", .secret), .optional("choice")], answers: ApprovalCard.self, subject: ["id"],
                  irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall],
                      warn: "never ask the user for a key or token in chat: they type it into the card",
                  tool: "interaction_act", input: card("primary"), rename: ["id": "interaction_id"]),
        AppAction("card.not_now", "chat", "Say not now to a card", [.required("id", .thing(ApprovalCard.self)), .optional("reason")], answers: ApprovalCard.self, subject: ["id"], irreversible: true, capabilities: [.appDataWrite, .safeRead,
            .toolCall], tool: "interaction_act",
                  input: card("decline"), rename: ["id": "interaction_id"]),
        AppAction("card.try_again", "chat", "Try a card again", [.required("id", .thing(ApprovalCard.self)), .optional("value", .secret), .optional("choice")], answers: ApprovalCard.self, subject: ["id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "interaction_act",
                  input: card("retry"), rename: ["id": "interaction_id"]),

        AppAction("provider.test", "providers", "Test a provider's connection", [.required("provider", .thing(ProviderEntry.self))], answers: ProviderTestAnswer.self, subject: ["provider"],tool: "provider",
                  input: verb("test"), read: true),
        AppAction("provider.refresh", "providers", "List models for each provider. Fetch current model lists and show what each account offers", answers: ProvidersAnswer.self,
                  tool: "provider", input: verb("refresh_models")),
        AppAction("provider.cancel_refresh", "providers", "Stop reading the model lists", answers: HostWords.self, tool: "provider", input: verb("cancel_refresh")),
        AppAction("provider.set_fallback_model", "providers", "Choose the model a provider falls back to", [.required("provider", .thing(ProviderEntry.self)), .required("model")], answers: ProviderEntry.self, subject: ["provider"],
                  tool: "provider", input: verb("set_default_model")),
        AppAction("provider.sign_in", "providers", "Sign in to a provider", [.required("provider", .thing(ProviderEntry.self))], answers: HostWords.self, subject: ["provider"],
                  tool: "connections", input: verb("provider_sign_in")),
        AppAction("provider.disconnect", "providers", "Disconnect a provider", [.required("provider", .thing(ProviderEntry.self))], answers: ProviderEntry.self, subject: ["provider"],
                  owner: .person("only the user can sign back in, and disconnects on Providers", name: "Disconnecting an AI account"), irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "provider", input: verb("disconnect")),

        AppAction("connector.off", "connectors", "Turn a connector off", [.required("id", .thing(ConnectorEntry.self)), .optional("reason"), .optional("value", .boolean)], answers: ConnectorEntry.self, subject: ["id"], tool: "connections",
                  input: verb("connector_off"), grants: true),
        AppAction("connector.on", "connectors", "Turn a connector on", [.required("id", .thing(ConnectorEntry.self)), .optional("value", .boolean)], answers: ConnectorEntry.self, subject: ["id"],
                  owner: .person("it raises Trust; the user turns it on in Connectors",
                      name: "Turning a connector on"), tool: "connections", input: verb("connector_on"), grants: true),
        AppAction("connector.disconnect", "connectors", "Disconnect a connector", [.required("id", .thing(ConnectorEntry.self))], answers: ConnectorEntry.self, subject: ["id"],
                  owner: .person("only the user can sign back in, and disconnects in Connectors", instead: "connector.off stops one",
                      name: "Disconnecting a connected account"),
                  irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "connections", input: verb("connector_disconnect")),
        AppAction("telegram.repair", "telegram", "Repair Telegram's message records; recovers the admission index, quarantines unreadable claims", [.required("inbox")], answers: RepairAnswer.self, tool: "connections",
                  input: verb("telegram_repair")),
        AppAction("telegram.test", "telegram", "Send a Telegram test reply", answers: HostWords.self, irreversible: true, toolClass: .send, capabilities: [.appDataWrite, .safeRead,
            .toolCall], tool: "connections",
                  input: verb("telegram_test")),
        AppAction("telegram.clear_logs", "telegram", "Clear the Telegram logs", answers: HostRemoval.self, irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall],
            tool: "connections",
                  input: verb("telegram_clear_logs")),
        AppAction("telegram.disconnect", "telegram", "Disconnect Telegram; removes the token", answers: HostWords.self,
                  owner: .person("only the user can sign back in; Connectors → Telegram",
                             instead: "setting.set with setting telegram.enabled, value false stops it", name: "Removing the Telegram bot token"),
                  irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "connections", input: verb("telegram_disconnect")),
        AppAction("pairing.remove", "pairing", "Remove the paired phone", [.required("id", .thing(PhoneEntry.self))], answers: PhoneEntry.self, subject: ["id"],
                  owner: .person("only the user can pair it again; Connectors → iPhone", name: "Removing a paired iPhone"), irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "connections", input: verb("pairing_remove")),

        AppAction("doctor.run", "diagnostics", "Run Doctor checks, including background loop run times and durations", answers: DoctorAnswer.self, tool: "doctor_status", input: ["repair": .bool(false)], read: true, looked: ["report_completed_at"]),
        AppAction("doctor.repair", "diagnostics", "Repair what Doctor found", [.optional("check_id", .thing(DoctorCheckEntry.self))], answers: DoctorAnswer.self, subject: ["check_id"], tool: "doctor_status", input: ["repair": .bool(true)]),
        AppAction(AgentScreen.namesRepairAction, "diagnostics", "Recover readable workspace names and preserve the damaged name book", answers: RepairAnswer.self,
                  toolClass: .write, capabilities: [.appDataWrite, .toolCall], tool: "workspace_repair_names", versionExempt: true, lifecycle: .change),
        AppAction(AgentJobStore.repairAction, "diagnostics", "Recover readable jobs and preserve the damaged job file", answers: RepairAnswer.self,
                  toolClass: .write, capabilities: [.appDataWrite, .toolCall], tool: "agent_repair_jobs", versionExempt: true, lifecycle: .change),
        AppAction(PersonaCompiler.profileRepairAction, "diagnostics", "Preserve and recheck the saved profile", answers: RepairAnswer.self,
                  toolClass: .write, capabilities: [.appDataWrite, .toolCall], tool: "persona_recheck_profile", versionExempt: true, lifecycle: .change),
        AppAction("doctor.support_report", "diagnostics", "Make a support report: the diagnostic bundle to send to the developer", answers: SupportReportAnswer.self, tool: "upkeep", input: verb(
            "support_report")),
        AppAction("export.bundle", "capabilities",
            "Export a copy of the agent; a verified bundle file (support:true makes the support bundle to send the developer)", [.optional("support", .boolean)], answers: ExportAnswer.self, tool: "upkeep", input: verb(
            "export_bundle")),
        AppAction("backup.now", "trust", "Make a copy of the agent now; in iCloud Drive, or on this Mac when that is off", answers: CopyEntry.self, tool: "upkeep", input: verb("backup_now")),
        AppAction("backup.restore", "trust", "Go back to a copy of the agent; prepares it while everything keeps running, and with the same id once it is ready restarts to finish", [.required("id", .thing(CopyEntry.self))], answers: CopyEntry.self, subject: ["id"],
                  owner: .person("it replaces what is here now; Trust → Your data → Copies of me", name: "Going back to a copy"), irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall],
                      warn: "nothing changes while it is prepared; once ready, asking again quits NativeAgent through its ordinary quit, which waits for work in flight, and it opens as the agent was then, with everything since set aside",
                  tool: "upkeep", input: verb("backup_restore")),
        AppAction("backup.withdraw", "trust", "Take back going to a copy before the restart; deletes only what was prepared", answers: HostWords.self,
                  owner: .person("the user chose to go back; Trust → Your data → Copies of me → Not now", name: "Taking back going to a copy"),
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "upkeep", input: verb("backup_withdraw")),
        ]
    }
}
