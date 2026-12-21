import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacActions+Perception.swift` | Screen capture, Mac reads (a look may name one of the app's windows by title), pointing, wait and activity |

struct MacScreenshotSaveArgs: DoorArgs {
    static let pathField = DoorFieldDescriptor.string("path", """
        PNG destination path; defaults to Desktop/Screenshot with the local date and time. Additional displays get numbered PNG \
        paths.
        """)
    static let windowIdField = DoorFieldDescriptor.int("window_id", "Exact visible window number; cannot combine with app or region.", minimum: 1)
    static let appField = DoorFieldDescriptor.string("app", "Exact running app name; captures its front visible window without activating it.")
    static let regionField = DoorFieldDescriptor.string("region", "x,y,width,height in screen points; cannot combine with app or window_id.")
    static let doorFields: [DoorFieldDescriptor] = [pathField, windowIdField, appField, regionField]

    let path: String?
    let windowId: DoorNumberLiteral?
    let app: String?
    let region: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.string(Self.pathField)
        windowId = try door.numberLiteral(Self.windowIdField)
        app = try door.string(Self.appField)
        region = try door.string(Self.regionField)
    }
}

private struct MacReadArgs: MacWireArgs {
    static let pathField = DoorFieldDescriptor.string("path", """
        Optional: read this file instead of the screen — an absolute path to a PDF or a plain-text file. Omit it to read \
        the live window’s text, including unsaved edits.
        """)
    static let appField = DoorFieldDescriptor.string("app", """
        Read this running app’s window without activating, raising or launching it, e.g. Preview. Missing/ambiguous app: \
        use the failure’s cause and remedy. Ignored with path, which reads the file.
        """)
    static let doorFields: [DoorFieldDescriptor] = [pathField, appField] + ToolSchema.senseViewProperties.map { DoorFieldDescriptor($0.0, $0.1, required: false) }

    let path: String?
    let app: String?
    let raw: Bool?
    let wrong: Bool?
    let why: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.string(Self.pathField)
        app = try door.string(Self.appField)
        raw = try door.bool(door.declaredField("raw"))
        wrong = try door.bool(door.declaredField("wrong"))
        why = try door.string(door.declaredField("why"))
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = path.map(JSONValue.string)
        fields[Self.appField.name] = app.map(JSONValue.string)
        fields["raw"] = raw.map(JSONValue.bool)
        fields["wrong"] = wrong.map(JSONValue.bool)
        fields["why"] = why.map(JSONValue.string)
        return fields
    }
}

private struct MacScreenArgs: MacWireArgs {
    static let pixelsField = DoorFieldDescriptor.bool("pixels", """
        Set true for actual primary-desktop pixels to verify visual outcomes, including overlapping windows and Liquid \
        Glass. Secret fields are masked; a window that cannot be fully inspected through Accessibility, including \
        NativeAgent's own, is masked in full. Requires existing Full Mac read authority and Screen Recording permission. No \
        focus change or permission prompt. With app, window or part it instead attaches that window's or region's image even when \
        its accessibility is rich. Image is transient and bounded so you see it at the receipt's own size (short side ≤ 768 \
        px); capture success is not action verification. Default false keeps the structured screen read.
        """)
    static let structuredField = DoorFieldDescriptor.bool("structured", """
        Include bounded, already-redacted controls for workspace selections in detail.controls. Each control's handle is \
        bound to that result's frame_id; return both to act for an exact selection. Default false keeps the concise natural \
        screen.
        """)
    static let senseScreenFrameField = DoorFieldDescriptor.string("__sense_screen_frame", """
        The frozen screen identity from More. To continue that page with its original handles, use the result's \
        Continue line: app {page, item} with the More object as item.
        """)
    static let senseTextOffsetField = DoorFieldDescriptor.int("__sense_text_offset", """
        The reading position from More; pass it unchanged with __sense_screen_frame and app.
        """)
    static let partField = DoorFieldDescriptor.string("part", """
        Optional: a section, thing, or status readout to inspect by name. Use hud/readouts for observed status values, or a \
        label such as Last drag or Energy to reveal a readout hidden by the ordinary display cap.
        """)
    static let appField = DoorFieldDescriptor.string("app", """
        Optional: observe this app instead of whatever is in front, without activating it (\"Mail\", \"Safari\"). A stopped \
        app is a successful running:false observation; a running app with no readable window reports running:true, \
        windows:0. An ambiguous name still requires clarification.
        """)
    static let windowField = DoorFieldDescriptor.string("window", """
        Optional: read this window of the app by its title (a panel such as Fonts or Colors, or another document window) instead \
        of its focused window. Act with the same window to press what it shows.
        """)
    static let doorFields: [DoorFieldDescriptor] = [pixelsField, structuredField, senseScreenFrameField, senseTextOffsetField, partField, appField,
        windowField] + ToolSchema.senseViewProperties.map { DoorFieldDescriptor($0.0, $0.1, required: false) }

    let pixels: Bool?
    let structured: Bool?
    let senseScreenFrame: String?
    let senseTextOffset: DoorNumberLiteral?
    let part: String?
    let app: String?
    let window: String?
    let raw: Bool?
    let wrong: Bool?
    let why: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        pixels = try door.bool(Self.pixelsField)
        structured = try door.bool(Self.structuredField)
        senseScreenFrame = try door.string(Self.senseScreenFrameField)
        senseTextOffset = try door.numberLiteral(Self.senseTextOffsetField)
        part = try door.string(Self.partField)
        app = try door.string(Self.appField)
        window = try door.string(Self.windowField)
        raw = try door.bool(door.declaredField("raw"))
        wrong = try door.bool(door.declaredField("wrong"))
        why = try door.string(door.declaredField("why"))
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pixelsField.name] = pixels.map(JSONValue.bool)
        fields[Self.structuredField.name] = structured.map(JSONValue.bool)
        fields[Self.senseScreenFrameField.name] = senseScreenFrame.map(JSONValue.string)
        fields[Self.senseTextOffsetField.name] = senseTextOffset?.wire
        fields[Self.partField.name] = part.map(JSONValue.string)
        fields[Self.appField.name] = app.map(JSONValue.string)
        fields[Self.windowField.name] = window.map(JSONValue.string)
        fields["raw"] = raw.map(JSONValue.bool)
        fields["wrong"] = wrong.map(JSONValue.bool)
        fields["why"] = why.map(JSONValue.string)
        return fields
    }
}

private struct MacWaitArgs: MacWireArgs {
    static let untilField = DoorFieldDescriptor.string("until", "Optional: return as soon as this text appears on screen (case-insensitive).")
    static let secondsField = DoorFieldDescriptor.int("seconds", "Optional: how long to watch. Default 10, max 60 (with agent: default 60, max 300).")
    static let agentField = DoorFieldDescriptor.string("agent", """
        Optional: a contact's name (as app agent.message takes it). Wait for its reply instead of watching the screen.
        """)
    static let conversationField = DoorFieldDescriptor.string("conversation", "Optional, with agent: the conversation name; omit for its current one.")
    static let doorFields: [DoorFieldDescriptor] = [untilField, secondsField, agentField, conversationField]

    let until: String?
    let seconds: DoorNumberLiteral?
    let agent: String?
    let conversation: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        until = try door.string(Self.untilField)
        seconds = try door.numberLiteral(Self.secondsField)
        agent = try door.string(Self.agentField)
        conversation = try door.string(Self.conversationField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.untilField.name] = until.map(JSONValue.string)
        fields[Self.secondsField.name] = seconds?.wire
        fields[Self.agentField.name] = agent.map(JSONValue.string)
        fields[Self.conversationField.name] = conversation.map(JSONValue.string)
        return fields
    }
}

private struct MacActivityQueryArgs: MacWireArgs {
    static let rangeField = DoorFieldDescriptor.choice("range", ActivityQueries.namedRanges,
        "Named range. Defaults to \(ActivityQueries.defaultRange). Ignored when `from` is given.")
    static let fromField = DoorFieldDescriptor.string("from", """
        Explicit range start: a calendar word or YYYY-MM-DD in the requested timezone, epoch seconds, or an ISO-8601 instant.
        """)
    static let toField = DoorFieldDescriptor.string("to", "Explicit range end, same formats as `from`. Defaults to now.")
    static let bundleIdField = DoorFieldDescriptor.string("bundle_id", "Restrict the answer to one app's bundle identifier, e.g. com.apple.Safari.")
    static let timezoneField = DoorFieldDescriptor.string("timezone", """
        IANA timezone for calendar bounds and day/hour buckets, e.g. Europe/London. Defaults to this Mac's current timezone.
        """)
    static let limitField = DoorFieldDescriptor.int("limit", "Maximum rows in the answer. Clamped to 50; the answer says what the cap removed.")
    static let doorFields: [DoorFieldDescriptor] = [rangeField, fromField, toField, bundleIdField, timezoneField, limitField]

    let range: String?
    let from: String?
    let to: String?
    let bundleId: String?
    let timezone: String?
    let limit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        range = try door.string(Self.rangeField)
        from = try door.string(Self.fromField)
        to = try door.string(Self.toField)
        bundleId = try door.string(Self.bundleIdField)
        timezone = try door.string(Self.timezoneField)
        limit = try door.numberLiteral(Self.limitField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.rangeField.name] = range.map(JSONValue.string)
        fields[Self.fromField.name] = from.map(JSONValue.string)
        fields[Self.toField.name] = to.map(JSONValue.string)
        fields[Self.bundleIdField.name] = bundleId.map(JSONValue.string)
        fields[Self.timezoneField.name] = timezone.map(JSONValue.string)
        fields[Self.limitField.name] = limit?.wire
        return fields
    }
}

private struct MacPointArgs: MacWireArgs {
    static let frameIdField = DoorFieldDescriptor.string("frame_id", """
        The look that found the place: its frame_id (image.id is the same). Required to ring with handle or at; a stale look refuses, so \
        look again.
        """)
    static let handleField = DoorFieldDescriptor.string("handle", """
        A control from that look's structured:true controls. The ring fits the control exactly. Give handle or at, not both.
        """)
    static let atField = DoorFieldDescriptor("at", ToolSchema.obj([
        ("type", .string("object")),
        ("properties", ToolSchema.obj([("x", ActionDescriptor.numSchema("Image pixels from the left edge.")),
            ("y", ActionDescriptor.numSchema("Image pixels from the top edge."))])),
        ("required", .array([.string("x"), .string("y")])),
        ("description", .string("A spot in pixels of that look's image; a 44-point ring is centred there.")),
    ]), required: false)
    static let labelField = DoorFieldDescriptor.string("label", """
        Required to ring: one line of at most 60 characters shown beside the ring, e.g. "Click Export here".
        """)
    static let ownField = DoorFieldDescriptor.string("own", """
        One of my own controls by name, ringed without a look: \(OwnControlName.allCases.map(\.rawValue).joined(separator: ", ")). Give it \
        alone, without frame_id, handle or at; the reply says only whether a visible control by that name was ringed.
        """)
    static let clearField = DoorFieldDescriptor.bool("clear", "Set true to take the ring down; nothing else is needed.")
    static let doorFields: [DoorFieldDescriptor] = [frameIdField, handleField, atField, ownField, labelField, clearField]

    let frameId: String?
    let handle: String?
    let at: JSONValue?
    let own: String?
    let label: String?
    let clear: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        frameId = try door.string(Self.frameIdField)
        handle = try door.string(Self.handleField)
        at = try door.value(Self.atField)
        own = try door.string(Self.ownField)
        label = try door.string(Self.labelField)
        clear = try door.bool(Self.clearField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.frameIdField.name] = frameId.map(JSONValue.string)
        fields[Self.handleField.name] = handle.map(JSONValue.string)
        fields[Self.atField.name] = at
        fields[Self.ownField.name] = own.map(JSONValue.string)
        fields[Self.labelField.name] = label.map(JSONValue.string)
        fields[Self.clearField.name] = clear.map(JSONValue.bool)
        return fields
    }
}

extension MacActions {
    static func screenshotActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacScreenshotSaveArgs.self,
                name: "mac_screenshot_save",
                availability: .files, run: { context, input in
                    try await context.client.impl_mac_screenshot_save(turn: context.turn, invocation: context.invocation, input: input, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Save a system screenshot as PNG with macOS screencapture only when a saved file is requested. To look at the screen or take \
                    a screenshot and describe it, use mac.look pixels:true, which respects owner takeover and writes no file. Saving defaults \
                    to all displays when window_id, app and region are omitted. Choose one window_id, a nonblank exact app name (front visible \
                    window) or a region to narrow the capture. The default path uses Desktop and macOS screenshot naming. Returns paths without \
                    sending pixels to the model. Requires Full Mac file access, Accessibility and Screen Recording. Existing files are refused.
                    """
            ),
        ]
    }

    static func perceptionActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacReadArgs.self,
                name: "read",
                availability: .accessibility, courier: .read, run: { context, input in
                    try await context.client.impl_mac_read_tool(turn: context.turn, invocation: context.invocation, tool: context.tool, input: input.wire.merging(context.transportMetadata) { argument, _ in argument }, surface: context.surface)
                },
                toolClass: .read, reach: .person,
                description: """
                    Read document text from an explicit file path or the live window. File: extracts PDF/plain text, limited to 32 MiB, 400 PDF \
                    pages and 400,000 characters. Window: merges verified overlap, bounded to 40 frames, 400,000 characters and 20 seconds; \
                    unknown overlap returns gaps and truncated. An incomplete first frame can leave the presence of text unknown. A scroll read with \
                    an unconfirmed start is truncated even when it reaches the end. It checks scroll restoration after movement. Read reached_end, \
                    truncation_reason and scroll_restored where returned. A stopped read may be incomplete. Presses/types/opens nothing. Page with \
                    app result.page and result_handle. Paging cannot recover unread source text. Secret lines become \"[redacted: <reason>]\". \
                    Vision reads up to eight PDF pages with empty text layers. See page_readings for coverage. Use the cause and remedy on failure. \
                    Full Mac Accessibility is required. A file path also requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacScreenArgs.self,
                name: "screen",
                availability: .accessibility, courier: .screen, run: MacScreenArgs.verbs,
                toolClass: .read, reach: .person, capabilities: [.toolCall],
                description: """
                    Look at the live screen now. Default: a structured page in words — SCREEN (app/window), WHERE (navigation), LIST/GRID or \
                    CANVAS, DO (controls), SAYS (status). Address a numbered row as 'row 3' (a bare number means a control labeled with it); \
                    look again for fresh evidence. Pass part to inspect a section or thing; part: menu reports the menu bar and its coverage. Pass app to \
                    read a named app without activating it, and window to read another of its windows by title (the look names its other open \
                    windows). A stopped app succeeds with status:ok, app and running:false; a running app with no \
                    readable window succeeds with running:true, windows:0 and any cheaply readable menus. Nothing is launched or opened. Act \
                    with the same app works there in the background when its target is available. Structured reads of NativeAgent itself are \
                    refused because self Accessibility reads deadlock; use app (desk.read, mind.inner_state, agent.introspect) for internal \
                    state. When a window's accessibility is thin (canvas, game, video), screen attaches one small image of just that window; \
                    part: 'visual region N' crops to that region. For actual visible desktop pixels, use pixels:true with no app, window or part. That \
                    capture reads the other windows through Accessibility only to find secret fields (passwords, card codes, keys), which it \
                    masks; a window it cannot fully inspect, including NativeAgent's own, is masked in full. It does not claim an action \
                    succeeded just because a screenshot was captured. A window read's detail carries last_input (agent, person or unknown) and \
                    person_idle_seconds (how long the user has been idle, never counting my own input by any route; left out while unknown, \
                    as when the user hasn't been seen since launch or Secure Input hides typing), plus permission: input_monitoring_needed \
                    when macOS does not yet let NativeAgent tell them apart; check it before bringing an app forward.
                    """
            ),
            ActionDescriptor(MacPointArgs.self,
                name: "point",
                availability: .accessibility, run: MacPointArgs.verbs,
                toolClass: .read, reach: .person, capabilities: [.toolCall],
                description: """
                    Show the user a place on screen: ring one control or spot a look found, with a one-line label beside it. Point \
                    instead of act when the user should do it themselves, when they asked where something is, or when the act needs \
                    authority I don't have. Give frame_id from that look with handle (a structured:true control) or at:{x, y} (pixels of \
                    its image), and label. Reads only: nothing is clicked, typed, raised or moved, and the pointer stays the user's. A \
                    stale look, a moved or covered control, a secret field or NativeAgent's own window refuses; look again. My own \
                    window is never looked at: to show one of my own controls (send, trust, the pane's Keep…), give own with its name \
                    and label instead, and the app rings it itself. The ring stays until the user clicks, scrolls or switches app, or \
                    until I act or point again; clear:true takes it down. Only in a turn the user began.
                    """
            ),
            ActionDescriptor(MacWaitArgs.self,
                name: "wait",
                availability: .accessibility, run: MacWaitArgs.verbs,
                toolClass: .read, reach: .person, capabilities: [.toolCall],
                description: """
                    Wait for the frontmost external Mac app's screen to settle or for `until` text to appear, for example while a page loads. \
                    This is not a general sleep or a wait for background jobs. Bounded (default 10s, max 60s); returns the final screen or a \
                    timeout. If NativeAgent is in front, use app {page:\"current\"} to inspect it; screen waiting cannot observe NativeAgent. \
                    With `agent`, wait for that contact's in-flight reply instead (default 60s, max 300s), returning the conversation as app \
                    agent.read shows it; no polling or resend needed.
                    """
            ),
            ActionDescriptor(MacActivityQueryArgs.self,
                name: "activity_query",
                availability: .activity, run: { context, input in
                    try await context.client.impl_activity_query_tool(turn: context.turn, tool: context.tool, input: input.wire.merging(context.transportMetadata) { argument, _ in argument }, surface: context.surface)
                },
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Summarize frontmost Mac apps and durations from the local activity log, not actions, typing or field contents. Recording \
                    must be on. Outside admitted Full Mac, activity-history model access must also be on and remote surfaces are refused. \
                    Trust-admitted Full Mac may return this bounded result to the selected provider on an admitted remote surface; it does not \
                    enable recording or change retention. Optional secret-redacted window titles are weak hints, never proof of content. \
                    Current exclusions also remove past spans, so totals may be below a full day. Read-only; at most 50 rows; an over-dense \
                    source range refuses instead of silently truncating. A refusal does not mean nothing happened.
                    """
            ),
        ]
    }
}
