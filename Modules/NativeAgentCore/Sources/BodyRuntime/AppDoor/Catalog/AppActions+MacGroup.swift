import PersistenceCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+MacGroup.swift` | Mac action declarations |

extension AppActions {
    static func macGroup() throws -> [AppAction] {
        try [
        .fold("screen", "mac", "Read the screen; the live one, as words; lists running apps when NativeAgent is frontmost. "
              + "app reads a running app's window without activation; part zooms in; "
              + "pixels:true adds a picture: with app, of that window only, where it sits; without app, of the desktop", examples: [["app": .string("<app name or bundle ID>")]], read: true,
              brief: "app reads a window in place. pixels adds its picture, or the desktop without app", answer: ["text"],
              looked: ["captured_at", "frame_id"]),
        .fold("act", "mac", "Click and type in an app; by name with verb + target (click, type with text, key, select, scroll…), or one flow "
              + "with steps:[…]: names, menu paths ('Format > Make Plain Text'), chords or {verb,target,text,mode}; "
              + "steps can carry holding and button, including image points with at/from. "
              + "Each step reads the window after it, and any step can wait with until:\"<text>\" (or be {verb:\"wait\",until}) "
              + "on the movement's one window before the next; the first failure, or a step whose effect is not known, stops the flow. A picture comes only when the result "
              + "depends on sight, always with its verdict in detail.pixels; none means the read shows it. The easy after is plain "
              + "text: after:\"<text>\" checks that text is on the act's window after the act; a handle act can name the readout "
              + "where its answer arrives (after:{expect:\"answer\",target}). app names the window: "
              + "every act reaches it where it sits, behind the user's own; an app that is not open is opened behind first", actArgs,
              ways: [.init("flow", ["steps"], sample: ["app": .string("<app>"), "steps": .array([.string("<button>"), .string("return")])]),
                     .init("single", ["verb"], sample: ["app": .string("<app>"), "verb": .string("click"), "target": .string("<control>")])],
              screen: true, opening: "Use steps for a flow or verb for one act. Full Mac Accessibility required. Named typing replaces by default. Read usage for focus and gestures.", answer: ["text"]),
        .fold("go", "mac", "Open an app, file, folder, web URL or Settings pane behind and read it (Shotgun brings it forward). "
              + "To show on Mac when asked, front:true. Files open in their default app, URLs in Chrome where the Mac has it, unless the user named another app", screen: true, answer: ["text"]),
        .fold("point", "mac", "Show the user a place: ring a control or spot a look found, or one of my own controls by "
              + "name (own), with a one-line label; nothing is clicked",
              ways: [.init("", ["frame_id", "handle", "label"]), .init("", ["frame_id", "at", "label"]),
                     .init("", ["own", "label"], sample: ["own": .string("send")]), .init("", fixed: ["clear": .bool(true)])], read: true, brief: "Rings a spot for the user without clicking"),
        .fold("wait", "mac", read: true),
        .fold("read", "mac", read: true),
        .fold("menu", "mac", read: true),
        .fold("menu_press", "mac", screen: true),
        .fold("clipboard_read", "mac", read: true),
        .fold("clipboard_write", "mac"),
        .fold("system_info", "mac", """
            Mac battery, disk (Data), system_disk (sealed), port owner, front app. busy:true for CPU, memory, disk I/O, \
            network upload/download by app, my backup. process by name/PID
            """, read: true, brief: "busy by app, front app, port owner",
              answer: ["macos_version", "person", "here", "version", "updates", "listeners", "front", "busy", "backup_loop"],
              whole: ["macos_version": [:], "here": [:], "version": [:], "updates": [:]], looked: ["uptime_seconds"]),
        AppAction("mac.apps", "mac", """
            Installed apps, default mail, calendar and document handlers. agent_door is an app’s MCP tool or switch
            """, [.optional("name"), .optional("all", .boolean)], answers: InstalledApps.self,
                 tool: "mac_apps", read: true, scope: "name filters apps by substring. Defaults stay visible."),
        AppAction("app.anatomy", "mac", """
            Inspect one installed Mac app without launching it. Read its bundle, URL declarations, static scripting dictionary,
            App Intents metadata, what its controls did when pressed, and passive permission status.
            """, [.required("app"), .optional("sections", .strings), .optional("include_sdef_xml", .boolean)], answers: AppAnatomy.self,
                 tool: "app_anatomy", read: true,
                 scope: """
                    Supply an exact bundle ID, app name, or installed .app path. Omit sections to read all six.
                    Choose from \(MacAppAnatomy.Section.allCases.map(\.rawValue).joined(separator: ", ")). Set include_sdef_xml for a clipped XML excerpt.
                    """).holding(.app),
        .fold("mac_screenshot_save", "mac"),
        .fold("mac_location", "mac", "Find where this Mac is", read: true, looked: ["age_seconds"]),
        .fold("location_read", "mac", "Read the user's location for weather here or nearby places", read: true, looked: ["age_seconds"]),
        .fold("mac_volume", "mac", "Read or change the sound volume; no args reads only", readWhen: ["level": .null, "adjust": .null, "muted": .null]),
        .fold("activity_query", "mac", read: true),
        .fold("context_lookup", "capabilities", read: true),
        .fold("request_interaction", "chat", ways: [
              .init("setup", ["target"], sample: ["kind": .string("connector"), "target": .string("mail")]),
              .init("choice", ["title", "options", "decline_consequence"], fixed: ["kind": .string("choose")],
                    sample: ["options": .array([.object(["id": .string("a"), "label": .string("<first>")]),
                                                 .object(["id": .string("b"), "label": .string("<second>")])])])]),
        .fold("artifact_find", "chat", read: true),
        .fold("work_context", "desk", read: true),
        ]
    }
}
