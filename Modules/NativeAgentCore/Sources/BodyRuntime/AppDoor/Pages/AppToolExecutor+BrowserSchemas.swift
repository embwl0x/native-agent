import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+BrowserSchemas.swift` | Browser and Chrome tool contracts in hand order |

extension AppToolExecutor {
    static let browserSchemas: [LLMToolSchema] = {
        let fieldsSchema = ToolSchema.obj([("type", .array([.string("object"), .string("string")])),
            ("additionalProperties", .object(["type": .array([.string("string"), .string("number"), .string("boolean")])])),
            ("description", .string("""
                Fields by shown label/row: {\"Email\":\"a@b.com\",\"Country\":\"Canada\",\"Remember me\":true} or \"Email: a@b.com; Country: Canada\".
                """))])
        let submitSchema = ToolSchema.obj([("type", .array([.string("string"), .string("boolean")])),
            ("description", .string("After fill: button label/row to click, or true for Enter in the last field."))])
        let snapshotDefault = "Optional; defaults to this tab's last-read page."
        let onlyInside = "Refuse with sets_off if the press could send or change anything outside the page."
        let target = ToolSchema.strSchema("Row number or whole name. Narrow a name with role and near.")
        let role = ToolSchema.strSchema("Shown role.")
        let near = ToolSchema.strSchema("Surrounding words.")

        return [
            LLMToolSchema(
                name: "browser.status",
                toolClass: .read,
                whose: .own,
                description: "Check my own built-in browser (the NativeAgent Browser window, not Chrome): whether it is open, what page it shows, and its recent runs.",
                parametersJSON: ToolSchema.params(properties: [], required: [])
            ),
            LLMToolSchema(
                name: "browser.open_url",
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                whose: .page,
                description: "Open a local address or a page I built in my own window, the visible NativeAgent Browser, recording a browser run receipt. The web is chrome.navigate where the Mac has Chrome.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("url", ToolSchema.strSchema("HTTP or HTTPS URL to open.")),
                        ("capture_source", ToolSchema.boolSchema("After navigation, capture visible page text to a source receipt. Defaults false.")),
                        ("capture_screenshot", ToolSchema.boolSchema("After navigation, capture a PNG screenshot receipt. Defaults false.")),
                        ("dry_run", ToolSchema.boolSchema("If true, only record a dry-run browser receipt. Defaults false.")),
                    ],
                    required: ["url"]
                )
            ),
            LLMToolSchema(
                name: "browser.read_text",
                toolClass: .read,
                whose: .page,
                description: "Read the page in my own browser; visible text of the current NativeAgent Browser page, persisting a source receipt. Current page must be http/https.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("dry_run", ToolSchema.boolSchema("If true, record a dry-run receipt without reading the page. Defaults false.")),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.read_links",
                toolClass: .read,
                whose: .page,
                description: "Read the links on the page in my own browser; the current NativeAgent Browser page, persisting a link-source receipt. Current page must be http/https.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("dry_run", ToolSchema.boolSchema("If true, record a dry-run receipt without reading links. Defaults false.")),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.screenshot",
                toolClass: .read,
                whose: .page,
                description: """
                    Take a picture of the page in my own browser; a PNG of the current NativeAgent Browser page, persisting a screenshot receipt. Current page must be http/https.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("dry_run", ToolSchema.boolSchema("If true, record a dry-run receipt without capturing an image. Defaults false.")),
                    ],
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_status",
                toolClass: .read,
                whose: .own,
                description: """
                    Check whether the user's Chrome is connected; through its extension, and which Chrome tabs are mine in the NativeAgent group. released lists the last eight tabs that \
                    stopped being mine in this app run, with their reason, time and URL.
                    """,
                parametersJSON: ToolSchema.params(properties: [], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_reload_extension",
                toolClass: .write, capabilities: [.safeRead, .toolCall],
                whose: .own,
                description: "Quietly reload the extension that controls my Chrome tabs. The NativeAgent group tabs stay open.",
                parametersJSON: ToolSchema.params(properties: [("dry_run", ToolSchema.boolSchema(
                    "Describe current connection without reloading the extension."))], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_setup",
                toolClass: .write, capabilities: [.axInjection, .outsideAppDataWrite, .toolCall],
                whose: .own,
                description: """
                    Set up control of Chrome tabs; the extension, verified to connect. Opens Chrome in front, turns on Developer mode and loads the \
                    bundled extension. Existing Trust and macOS grants apply.
                    """,
                parametersJSON: ToolSchema.params(properties: [("dry_run", ToolSchema.boolSchema(
                    "Describe current connection without preparing files or opening apps."))], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_close_tab",
                toolClass: .write, capabilities: [.appDataWrite, .toolCall],
                whose: .own,
                description: """
                    Close a Chrome tab I opened (mine, in the NativeAgent group). Omit tab_id for this conversation's tab. The user's own tabs cannot be closed.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", BrowserTab.argument),
                    ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema(
                        "Optional observed user sequence; omit to use the current page's sequence."))),
                ], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_hand_over",
                toolClass: .write, capabilities: [.appDataWrite, .toolCall],
                whose: .own,
                description: """
                    Give my Chrome tab to the user when its page asks for something only they can do (a sign-in, a code, a check that the visitor is a \
                    person), and hold the errand on it. One card tells them on the Mac, phone and Telegram; the errand comes back by itself when the page \
                    opens there or they close the tab, so there is nothing to wait for or ask again in this turn.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("url", ToolSchema.strSchema("The HTTP(S) address the errand needs behind that page.")),
                    ("needs", ToolSchema.strSchema("What the user has to do there, as it follows \"to\": sign in, type the code.")),
                    ("then", ToolSchema.strSchema("The errand's next step in my own words; it is filed on the Desk. Not needed with handle.")),
                    ("handle", ToolSchema.strSchema("desk.N when the errand is already a Desk item; that item waits instead of a new one.")),
                    ("tab_id", BrowserTab.argument),
                ], required: ["url", "needs"])
            ),
            LLMToolSchema(
                name: "browser.chrome_look",
                toolClass: .read,
                whose: .page,
                description: """
                    Look at the current picture of my Chrome tab without activating or moving it. Internal pages return \
                    one line with their title, URL and no-reader reason (read_mode none), without a picture attempt. Omit tab_id for this conversation's tab. \
                    The user's tabs cannot be looked at.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", BrowserTab.argument),
                ], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_navigate",
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                whose: .page,
                description: """
                    Open an address, or go back or forward, in a background tab of Chrome and read it. To show a URL use mac.go {name:url,front:true}. By default, reuses this conversation's last tab \
                    if it is still in the NativeAgent group or opens one there. The user's tabs are never used. Chrome's exact document and landed URL \
                    identify arrival, including internal pages and PDFs. Returns main content \
                    as numbered rows, or the displayed picture with a no-DOM note for PDFs/pages without DOM access; PDF text remains unavailable \
                    from this picture reader. Internal pages return one title/URL/no-reader line with read_mode none. Unsupported schemes such as \
                    javascript: and data: refuse \
                    before any tab changes. new_tab:true opens another inactive tab. Omit tab_id. The \
                    read follows the document to content or load. Stop cancels \
                    the wait. url back/forward moves through this tab's history. \
                    fields + submit fills/sends a form in this call.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("url", ToolSchema.strSchema("Always given: the HTTP(S) destination, or back / forward to go through this tab's history like the Back button.")),
                        ("new_tab", ToolSchema.boolSchema("Open another background tab in the NativeAgent group. Omit tab_id; requires a destination URL.")),
                        ("find", ToolSchema.strSchema("Start the returned read at the first element containing this text, ignoring case.")),
                        ("fields", fieldsSchema),
                        ("submit", submitSchema),
                        ("scope", ToolSchema.enumStringSchema(["main_content", "page"],
                            "Returned page: main_content (default) or page to include the site's nav.")),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_snapshot",
                toolClass: .read,
                whose: .page,
                description: """
                    Read my Chrome tab after navigation. still_arriving names pending content. Reads never \
                    change this chat's tab. Name another by tab_id. Stop cancels. Read in order, including inline links. \
                    Main content precedes sidebars; every frame's content precedes overlays. Partial names an unread \
                    part and its cause. Consent is never dismissed. Images/charts are named in place with size; \
                    chrome.look shows the picture. Internal pages \
                    return one title/URL/no-reader line with read_mode none. Other pages and PDFs without DOM access return the displayed picture with \
                    read_mode picture and an explicit reason; PDF text remains unavailable from this picture reader. Act \
                    with node_id (row number as a string or label). Read folded sections with the supplied more \
                    address; scrolling remains an action. scope page adds site nav.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional user-sequence proof from the Chrome reader."))),
                        ("max_nodes", ToolSchema.intSchema("Maximum rows, 1 through 2000; default 400.")),
                        ("max_text_chars", ToolSchema.intSchema(
                            "Maximum readable text characters, 1 through 200000; default 32000. Transport stays bounded to 1000000 UTF-8 bytes.")),
                        ("find", ToolSchema.strSchema("Start at the first element containing this text, ignoring case. Omit more; an unobserved match is limited to the rendered material walked.")),
                        ("scope", ToolSchema.enumStringSchema(["page", "main_content"], """
                            Rendered page or main_content: declared main regions, else article bodies, else the document body, excluding navigation. Reports \
                            when no main/article region was declared; scope page includes navigation.
                            """)),
                        ("more", ToolSchema.strSchema("""
                            The supplied More address (the more string in next); names its own tab and document, so tab_id need not be repeated. Continues \
                            the rendered content without scrolling and follows an unchanged content anchor when layout moves.
                            """)),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_click",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: """
                    Click one live control, e.g. {node_id:"Mute",role:"button",near:"Call bar"}. Returns the page or choices. Where required, I ask before sending, buying, deleting or signing in.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", target), ("role", role), ("near", near),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_media",
                toolClass: .write, capabilities: [.safeRead, .toolCall],
                whose: .page,
                description: """
                    Play, pause or seek the first audio/video in my Chrome tab, and only that player. Reports paused state, current time and whether the \
                    player confirmed it: playback advancing, the player pausing, the seek landing. Resume uses play; stop-playing uses pause.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", BrowserTab.argument),
                    ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema(
                        "Optional observed user sequence; omit to use the current tab's sequence."))),
                    ("operation", ToolSchema.enumStringSchema(["play", "pause", "seek"], "Media operation.")),
                    ("seconds", .object(["type": .string("number"), "minimum": .int(0), "description": .string(
                        "Nonnegative playback position in seconds; required for seek.")])),
                ], required: ["operation"])
            ),
            LLMToolSchema(
                name: "browser.chrome_scroll",
                toolClass: .read,
                whose: .page,
                description: """
                    Scroll my Chrome tab or a scrollable row by delta_y pixels. Returns newly visible rows, distance moved and remaining below; explicitly \
                    reports no movement.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema("""
                            Snapshot id when targeting a node. For page scrolling omit both optional IDs or supply both as empty strings.
                            """)),
                        ("target_node_id", ToolSchema.strSchema("Optional scrollable node id. Node scrolling requires both exact IDs from a fresh snapshot.")),
                        ("delta_x", ToolSchema.intSchema("Horizontal scroll delta.")),
                        ("delta_y", ToolSchema.intSchema("Vertical scroll delta.")),
                    ],
                    required: ["delta_y"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_fill",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: """
                    Fill one control with node_id and value, or one form with fields {label or row: value} then submit (button or true for Enter). \
                    Checks all fields before typing and before sending. Returns kept values and the page or where it stopped. Don’t repeat sent fields. \
                    The user types passwords and one-time codes.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("fields", fieldsSchema),
                        ("submit", submitSchema),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", target), ("role", role), ("near", near),
                        ("value", ToolSchema.strSchema("Replacement text for node_id, at most 50000 characters; required with node_id. An empty string clears the field; a file field can only be cleared.")),
                    ],
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_type",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: """
                    Append text to a sequential text-editing row (number or label) in my Chrome tab through Chrome's trusted input, up to 20 s. Returns \
                    acknowledged input progress, the actual field readback and the fresh page. Assess changed-by-page text before continuing; never automatically replay \
                    uncertain input. Atomic date/time/color/range/file controls use fill.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Editable row: its number or label.")),
                        ("text", ToolSchema.strSchema("Text to append, at most 50000 characters.")),
                        ("delay_ms", ToolSchema.intSchema("Optional delay between characters, 0 through 250 milliseconds.")),
                    ],
                    required: ["node_id", "text"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_select",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: "Choose options in a select row in my Chrome tab by value, label or label=value (as shown, * selected); words that fit two options are refused.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", target), ("role", role), ("near", near),
                        ("values", ActionDescriptor.stringArraySchema(
                            "Option values or labels; single-select rows take exactly one.", minItems: 1, maxItems: 100)),
                    ],
                    required: ["node_id", "values"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_keypress",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: """
                    Press a key or chord on one live control. Returns the page and what changed. Use chrome.scroll to scroll and chrome.navigate for back.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", target), ("role", role), ("near", near),
                        ("key", ToolSchema.strSchema("""
                            Enter, Tab, Shift+Tab, Escape, ArrowDown/Up/Left/Right, Home, End, PageUp, PageDown, Backspace, Delete, Space, Control+A, Meta+A, \
                            or one character (j, k, /).
                            """)),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["node_id", "key"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_set_checked",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: "Set a checkbox, radio or switch row in my Chrome tab on or off (idempotent). Returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Checkable row: its number or label.")),
                        ("checked", ToolSchema.boolSchema("true turns it on, false turns it off.")),
                    ],
                    required: ["node_id", "checked"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_double_click",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: "Double-click a row (number or label) in my Chrome tab. Verified by what changed; returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row: its number or label.")),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_drag",
                toolClass: .write,
                whose: .page,
                description: """
                    Drag a drag-advertising node onto a drop-advertising node in one exact fresh snapshot/frame of my Chrome tab. Uses synthetic HTML events and page \
                    DataTransfer handlers without activating the tab. Target must accept dragover. dropDispatched does not prove success; check returned \
                    page. No OS/file dragging or pointer-only canvas gestures. Never automatically retry unknown outcomes.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema("Fresh snapshot containing both endpoints.")),
                        ("node_id", ToolSchema.strSchema("Source row number or label advertising drag.")),
                        ("target_node_id", ToolSchema.strSchema("Target row number or label advertising drop; acceptance is checked during the operation.")),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["snapshot_id", "node_id", "target_node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_wait",
                toolClass: .read,
                whose: .page,
                description: """
                    Wait up to 10 s for words to appear in my Chrome tab (text), for a row or region to become visible/hidden/enabled/disabled, to change \
                    or to settle, or for the whole tab to settle. page is the very read that ended the wait. Any outcome but succeeded says what \
                    was not met and still returns the page as last seen. Rarely needed: acts already wait for navigation.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("condition", ToolSchema.enumStringSchema(["element_state", "navigation_settled", "text"], "Wait condition.")),
                        ("snapshot_id", ToolSchema.strSchema("Exact current snapshot id for element_state.")),
                        ("node_id", ToolSchema.strSchema("Row number or label that advertised wait for element_state.")),
                        ("state", ToolSchema.enumStringSchema(["visible", "hidden", "enabled", "disabled", "changed", "settled"], """
                            Required element state. changed: anything in that row or region is different from when the wait began; settled: it changed no more \
                            for settle_ms.
                            """)),
                        ("text", ToolSchema.strSchema("Words the page must show, for condition text.")),
                        ("timeout_ms", ToolSchema.intSchema("Bounded timeout from 100 through 10000 milliseconds. Defaults 5000.")),
                        ("settle_ms", ToolSchema.intSchema(
                            "Quiet interval for navigation_settled and state settled, 0 through 2000 milliseconds.")),
                    ],
                    required: ["condition"]
                )
            ),
        ]
    }()
}
