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
        .fold("screen", "mac", "Read the live screen as words; lists running apps when NativeAgent is frontmost. "
              + "app reads a running app's window without activation; part zooms in; "
              + "pixels:true adds a picture: with app, of that window only, where it sits; without app, of the desktop", read: true, answer: ["text"]),
        .fold("act", "mac", "Act by name with verb + target (click, type with text, key, select, scroll…), or one flow "
              + "with steps:[…]: names, menu paths ('Format > Make Plain Text'), chords or {verb,target,text,mode}; "
              + "steps can carry holding and button, including image points with at/from. "
              + "Each step reads the window after it, and any step can wait with until:\"<text>\" (or be {verb:\"wait\",until}) "
              + "on the movement's one window before the next; the first failure or unconfirmed step stops the flow. A picture comes only when the result "
              + "depends on sight, always with its verdict in detail.pixels; none means the read verified it. The easy after is plain "
              + "text: after:\"<text>\" checks that text is on the act's window after the act; a handle act can name the readout "
              + "where its answer arrives (after:{expect:\"answer\",target}). app names the window: "
              + "act in front if frontmost, otherwise where it sits (brought forward while "
              + "Shotgun is up); an app that is not open is opened behind first", actArgs, screen: true, proves: "mac.look", answer: ["text"]),
        .fold("go", "mac", "Open an app, file, folder, http/https URL or System Settings pane, then read a fresh "
              + "screen. Without front it opens/launches behind (in front while Shotgun is up) and reads that "
              + "app's window; use front:true only when asked to bring it forward", screen: true, answer: ["text"]),
        .fold("point", "mac", "Show the user a place: ring a control or spot a look found, or one of my own controls by "
              + "name (own), with a one-line label; nothing is clicked", read: true),
        .fold("wait", "mac", read: true),
        .fold("read", "mac", read: true),
        .fold("menu", "mac", read: true),
        .fold("menu_press", "mac", screen: true),
        .fold("clipboard_read", "mac", read: true),
        .fold("clipboard_write", "mac"),
        .fold("system_info", "mac", """
            Read system, network, battery and named Data/System volume capacity; disk is Data, system_disk is the sealed System volume; \
            listening or port names which process owns a listening local port
            """, read: true, answer: ["macos_version", "person", "here", "version", "updates", "listeners"],
              whole: ["macos_version": [:], "here": [:], "version": [:], "updates": [:]]),
        AppAction("mac.apps", "mac", """
            List installed apps or check one by name; returns name, bundle ID, path, version and scriptability
            """, [.optional("name"), .optional("all", .boolean)],
                 tool: "mac_apps", read: true, scope: "installed apps applications what apps do I have; name: optional substring filter"),
        AppAction("app.anatomy", "mac", """
            Inspect one installed Mac app without launching it. Read its bundle, URL declarations, static scripting dictionary,
            App Intents metadata, learned app map and passive permission status.
            """, [.required("app"), .optional("sections", .strings), .optional("include_sdef_xml", .boolean)],
                 tool: "app_anatomy", read: true,
                 scope: """
                    Supply an exact bundle ID, app name, or installed .app path. Omit sections to read all six.
                    Choose from \(MacAppAnatomy.Section.allCases.map(\.rawValue).joined(separator: ", ")). Set include_sdef_xml for a clipped XML excerpt.
                    """),
        .fold("mac_screenshot_save", "mac"),
        .fold("mac_location", "mac", "Where this Mac is", read: true),
        .fold("location_read", "mac", "Read the user's location for weather here or nearby places", read: true),
        .fold("mac_volume", "mac", "Read or change volume; no args reads only", readWhen: ["level": .null, "adjust": .null, "muted": .null]),
        .fold("activity_query", "mac", read: true),
        .fold("context_lookup", "capabilities", read: true),
        .fold("request_interaction", "chat"),
        .fold("artifact_find", "chat", read: true),
        .fold("work_context", "desk", read: true),
        ]
    }
}
