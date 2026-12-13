import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActions+Act.swift` | One admitted Mac act and compound steps |

private struct MacActArgs: MacWireArgs {
    private static let holdingSchema = ToolSchema.strSchema("""
        Optional keys/modifiers held around a physical action, such as `w d`, `shift`, or `cmd+w`. Works with pointer hold, including \
        right-button hold while movement keys are down. Not valid with a keyboard hold (put all keys in its target) or literal type.
        """)
    private static let buttonSchema = ToolSchema.enumStringSchema(["auto", "left", "right"], """
        Use auto for the ordinary/default action, including key, type, scroll, move, and hover. Use left or right only to request an \
        explicit mouse button on click, open (double-click), drag, or pointer hold. Right drag sends genuine right-button events, not \
        Control-left-drag. Omission is equivalent to auto.
        """)
    private static let point: [(String, JSONValue)] = [
        ("type", .string("object")),
        ("additionalProperties", .bool(false)),
        ("properties", ToolSchema.obj([("x", ActionDescriptor.numSchema("Image pixels from the left edge.")), ("y", ActionDescriptor.numSchema("Image pixels from the top edge."))])),
        ("required", .array([.string("x"), .string("y")])),
    ]
    private static let atSchema = ToolSchema.obj(point + [("description", .string("""
        Instead of a target, give a point in pixels of the delivered image. Supports click, type (click then type into the focused editor), \
        double_click, right_click, hover, move or hold. The point must map inside the front window.
        """))])
    private static let fromSchema = ToolSchema.obj(point + [("description", .string("""
        For drag by point: where it starts, in pixels of the image; give `to` as a point too.
        """))])
    private static let imageSchema = ToolSchema.strSchema("""
        The screen observation's reference (frame_id and image.id are the same). With at/from: its delivered image's pixels. Omitted: the \
        latest screen image this session was handed. Moved, resized, replaced or covered windows, changed controls, and missing \
        capture-time control identity refuse the old point; take a fresh image.
        """)
    private static let screenAddress = ToolSchema.obj([
        ("type", .string("object")),
        ("properties", ToolSchema.obj([
            ("handle", ToolSchema.strSchema()), ("frame_id", ToolSchema.strSchema()),
            ("app", ToolSchema.strSchema()), ("target", ToolSchema.strSchema()),
            ("__sense_screen_frame", ToolSchema.strSchema()), ("label", ToolSchema.strSchema()),
        ])),
        ("anyOf", .array([
            ToolSchema.obj([("required", .array([.string("handle"), .string("frame_id")]))]),
            ToolSchema.obj([("required", .array([.string("app"), .string("target"), .string("__sense_screen_frame")]))]),
        ])),
    ])
    private static let scrollDirections = MacActScrollDirection.allCases.map(\.rawValue)
    static let verbField = DoorFieldDescriptor.choice("verb", MacFourVerbs.actionVerbs, """
        What to do. focus sets accessibility focus on a control that offers it. press = key for a key/chord (cmd+s, \
        return), click for a named control. double_click and right_click are the real mouse gestures.
        """)
    static let targetField = DoorFieldDescriptor("target", ToolSchema.obj([
            ("anyOf", .array([ToolSchema.strSchema(), screenAddress])),
            ("description", .string("""
                Omit for scroll of main content or replace-mode type into editable focus. Otherwise the name as the screen \
                shows it, or the complete target object returned by that screen (handle/frame_id or a native-surface address). \
                For hold, `key w d` holds W and D simultaneously for seconds. For key, a space-separated sequence remains \
                sequential and `key:36` uses physical key code 36.
                """)),
        ]), required: false)
    static let handleField = DoorFieldDescriptor.string("handle", "Exact control from screen structured:true, with its frame_id (omitted: the latest look). Supports "
        + MacFourVerbs.selectionVerbs.joined(separator: ", ") + """
         on that same live element (press aliases click). Only scroll accepts direction and scroll_amount. A handle \
        takes no point, drag, holding or repeat options; button right means right_click. A stale handle requires a fresh screen read.
        """)
    static let frameIdField = DoorFieldDescriptor.string("frame_id", """
        The screen observation's reference, shared by handles and image pixels; image is an alias. Required with handle. \
        Old handles are refused; read the screen again to get current choices.
        """)
    static let textField = DoorFieldDescriptor.string("text", "For `type`: the literal text. Append adds exactly this text; include a newline when needed.")
    static let modeField = DoorFieldDescriptor.choice("mode", ["replace", "append"], """
        For named `type`: replace (default) keeps form-fill behavior and may replace the whole value; append inserts at the \
        verified end, preserves prior text, and never sets the whole value. Append requires a named accessibility text \
        target and verified contents/end; otherwise it refuses. Omit or use replace for other verbs.
        """)
    static let directionField = DoorFieldDescriptor.choice("direction", scrollDirections,
        "For `scroll`: which way to move. Left/right sends horizontal wheel input.")
    static let scrollAmountField = DoorFieldDescriptor.int("scroll_amount", """
        For scroll: wheel magnitude from 1 to 120 lines. Omit or use 0 for the default, three lines for a handle. \
        Other handle verbs require omission. A positive amount requests wheel input.
        """, minimum: 0, maximum: 120)
    static let toField = DoorFieldDescriptor("to", ToolSchema.obj([("anyOf", .array([ToolSchema.strSchema(), ToolSchema.obj(point)])), ("description", .string("""
        For `drag`: the named/numbered destination. A displayed canvas is also a target: drag from 'left side of canvas' to \
        'right side of canvas', or use top/bottom corners. Move, hover, pointer hold and scroll also accept canvas; fresh \
        geometry and obstruction checks stay automatic. With `from`, a point {x, y} in the same image's pixels.
        """))]), required: false)
    static let atField = DoorFieldDescriptor("at", atSchema, required: false)
    static let fromField = DoorFieldDescriptor("from", fromSchema, required: false)
    static let imageField = DoorFieldDescriptor("image", imageSchema, required: false)
    static let toAppField = DoorFieldDescriptor.string("to_app", """
        Drag destination in another running app, e.g. Mail. Resolves to without activation; if the drop needs the front, \
        stops with needs_front unless the task explicitly requests front:true. Reports any focus move and cause. \
        Missing/ambiguous app or target, source obstruction, or crossing a password field stops the drag: follow the \
        failure’s cause and remedy. holding:option/cmd selects the app’s copy/move variant. For text, prefer \
        mac.clipboard_write and paste.
        """)
    static let againField = DoorFieldDescriptor.bool("again", "Run every step again, even ones a stopped batch already landed.")
    static let stepsField = DoorFieldDescriptor("steps", ToolSchema.obj([
            ("type", .string("array")),
            ("maxItems", .int(12)),
            ("description", .string("""
                Optional: up to 12 acts in ONE call, in order — [\"AC\",\"9\",\"×\",\"8\",\"=\"] (a string presses/clicks that \
                name, a menu path like 'File > Save', or a key/chord) or {verb, target, text, mode}, or {verb,handle,frame_id}. \
                A handle records control identity; each step resolves it live in its recorded window and stops if it cannot be \
                confirmed. frame_id may be inherited from the call; every look and image the steps name must still be held when the \
                call starts, or no step runs. An unknown step field or point field refuses the whole call before any act. \
                The flow reads the window fresh for each step, verifies each act, and stops on the first failure. With steps, top-level \
                verb/target/mode are ignored; each step chooses its own mode (replace by default), and app/front apply to all. \
                Waiting is not a step: call mac.wait {seconds} after the act.
                """)),
            ("items", ToolSchema.obj([("anyOf", .array([
                ToolSchema.obj([("type", .string("string"))]),
                ToolSchema.obj([
                    ("type", .string("object")),
                    ("additionalProperties", .bool(false)),
                    ("properties", ToolSchema.obj([
                        ("verb",
                            ToolSchema.strSchema(MacFourVerbs.actionVerbs.joined(separator: ", ")
                            + ". The same verbs and synonyms as a single act.")),
                        ("handle", ToolSchema.strSchema("""
                            Control identity from structured screen, with frame_id here or inherited from the call. Supports \
                            the same handle verbs as a single act. Only scroll takes direction (or to) and scroll_amount. \
                            A handle step takes no named target, point or holding; button right means right_click.
                            """)),
                        ("target", ToolSchema.strSchema("""
                            The name, as the screen shows it. Required for append; omit for scroll of the main content, \
                            replace-mode type into editable focus, a handle selection, or when at/from gives a point.
                            """)),
                        ("to", ToolSchema.obj([("anyOf", .array([ToolSchema.strSchema(), ToolSchema.obj(point)])), ("description",
                            .string("For drag: the named destination, or with `from` a point {x, y} in image pixels. For a handle scroll: an alias for direction."))])),
                        ("direction", ToolSchema.enumStringSchema(scrollDirections,
                            "For a named, handle or targetless scroll: which way to move. Defaults to down.")),
                        ("scroll_amount", ToolSchema.intSchema(
                            "For a named, handle or targetless scroll: wheel magnitude in lines. Omit or use 0 for the default.",
                            minimum: 0, maximum: 120)),
                        ("at", atSchema),
                        ("from", fromSchema),
                        ("image", imageSchema),
                        ("frame_id", imageSchema),
                        ("holding", holdingSchema),
                        ("button", buttonSchema),
                        ("text", ToolSchema.strSchema("For type: the literal text; include a newline when append should add a line.")),
                        ("value", ToolSchema.obj([
                            ("description", .string("Literal text when text is omitted.")),
                            ("allOf", .array([ToolSchema.nullable(ToolSchema.strSchema())])),
                        ])),
                        ("mode", ToolSchema.enumStringSchema(["replace", "append"], """
                            For named type: replace (default) keeps form-fill behavior; append preserves prior text and inserts \
                            at its verified end. Append requires a named accessibility text target; it never replaces the whole \
                            value. Omit or use replace for other verbs.
                            """)),
                    ])),
                    ("required", .array([.string("verb")])),
                ]),
            ]))])),
        ]), required: false)
    static let appField = DoorFieldDescriptor.string("app", """
        Optional: act in this running app's window (\"TextEdit\", \"Mail\") without bringing it forward. Works for \
        accessibility clicks, typing, select, toggle and open; effects that need the screen stop with needs_front and say \
        why.
        """)
    static let frontField = DoorFieldDescriptor.bool("front", """
        Only when explicitly requested by the task. With app: bring that app forward for this act (menus, keys), then request \
        restoration of the previous front app. Not needed when the app is already in front or Shotgun is up. A name it lacks raises \
        nothing. front_seconds is the rounded time from requesting the foreground to requesting restoration, not time observed in front.
        """)
    static let secondsField = DoorFieldDescriptor.number("seconds", """
        For hover or hold: duration up to 10 seconds. For drag: paced travel duration, bounded 0.08–2 seconds; 0 or \
        omission uses 0.24 seconds. Drag duration controls movement, not two endpoint pauses.
        """, minimum: 0, maximum: 10)
    static let repeatCountField = DoorFieldDescriptor.int("repeat", """
        Optional bounded burst count. The target is freshly re-resolved before every attempt; planning and real elapsed \
        execution are capped at 30 seconds.
        """, minimum: 1, maximum: 12)
    static let intervalField = DoorFieldDescriptor.number("interval", "Optional pause between repeated attempts.", minimum: 0, maximum: 2)
    static let holdingField = DoorFieldDescriptor("holding", holdingSchema, required: false)
    static let buttonField = DoorFieldDescriptor("button", buttonSchema, required: false)
    static let afterField = DoorFieldDescriptor("after", .object([
        "description": .string("""
            With handle and frame_id only. answer: for any handle verb, target names one other readout handle from the same look \
            (structured controls.readouts) as where the act's answer arrives (a display, a total, a status line); the act verifies when \
            that readout changes, and the receipt's answer.value carries its new reading. A secret or unreadable readout is refused. text: \
            an exact non-secret type/replace's complete value. surface, state, selected, focus, dismissed, window_title and ax_path_exists \
            are unavailable.
            """),
        "anyOf": .array([
            .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("expect"), .string("target")]),
                "properties": ToolSchema.obj([
                    ("expect", ToolSchema.enumStringSchema(["answer"])),
                    ("target", ToolSchema.strSchema("A readout handle from the act's own look (controls.readouts), other than the acted handle.")),
                    ("within_ms", ToolSchema.intSchema("Optional settling budget.", minimum: 0, maximum: MacActClosedLoop.maxWaitMs)),
                ]),
            ]),
            .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("expect"), .string("value")]),
                "properties": ToolSchema.obj([
                    ("expect", ToolSchema.enumStringSchema(["text"])),
                    ("value", .object(["type": .string("string"), "pattern": .string("^[0-9a-f]{64}$"),
                        "description": .string("Lowercase SHA-256 of the expected complete UTF-8 AXValue.")])),
                    ("target", ToolSchema.strSchema("Optional. Use the deed's same handle.")),
                    ("within_ms", ToolSchema.intSchema("Optional settling budget.", minimum: 0, maximum: MacActClosedLoop.maxWaitMs)),
                ]),
            ]),
        ]),
    ]), required: false)
    static let cleanupField = DoorFieldDescriptor("cleanup", .object([
        "type": .string("object"), "additionalProperties": .bool(false),
        "description": .string("With after, restore the captured prior AXValue once on an observed mismatch if the same field still holds the write and Stop has not arrived. press, key, dismiss and unobserved are unavailable."),
        "required": .array([.string("verb"), .string("when")]),
        "properties": ToolSchema.obj([
            ("verb", ToolSchema.enumStringSchema(["restore_text"])),
            ("when", ToolSchema.enumStringSchema(["mismatch"])),
            ("target", ToolSchema.strSchema("Optional. Use the deed's same handle.")),
            ("reversible_only", .object(["type": .string("boolean"), "const": .bool(true)])),
        ]),
    ]), required: false)
    static let doorFields: [DoorFieldDescriptor] = [verbField, targetField, handleField, frameIdField, textField, modeField, directionField, scrollAmountField, toField, atField, fromField, imageField, toAppField, againField, stepsField, appField, frontField, secondsField, repeatCountField, intervalField, holdingField, buttonField, afterField, cleanupField]

    let verb: String?
    let target: JSONValue?
    let handle: String?
    let frameId: String?
    let text: String?
    let mode: String?
    let direction: String?
    let scrollAmount: DoorNumberLiteral?
    let to: JSONValue?
    let at: JSONValue?
    let from: JSONValue?
    let image: String?
    let toApp: String?
    let again: Bool?
    let steps: JSONValue?
    let app: String?
    let front: Bool?
    let seconds: DoorNumberLiteral?
    let repeatCount: DoorNumberLiteral?
    let interval: DoorNumberLiteral?
    let holding: String?
    let button: String?
    let after: JSONValue?
    let cleanup: JSONValue?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        verb = try door.string(Self.verbField)
        target = try door.value(Self.targetField)
        handle = try door.string(Self.handleField)
        frameId = try door.string(Self.frameIdField)
        text = try door.string(Self.textField)
        mode = try door.string(Self.modeField)
        direction = try door.string(Self.directionField)
        scrollAmount = try door.numberLiteral(Self.scrollAmountField)
        to = try door.value(Self.toField)
        at = try door.value(Self.atField)
        from = try door.value(Self.fromField)
        image = try door.string(Self.imageField)
        toApp = try door.string(Self.toAppField)
        again = try door.bool(Self.againField)
        steps = try door.value(Self.stepsField)
        app = try door.string(Self.appField)
        front = try door.bool(Self.frontField)
        seconds = try door.numberLiteral(Self.secondsField)
        repeatCount = try door.numberLiteral(Self.repeatCountField)
        interval = try door.numberLiteral(Self.intervalField)
        holding = try door.string(Self.holdingField)
        button = try door.string(Self.buttonField)
        after = try door.value(Self.afterField)
        cleanup = try door.value(Self.cleanupField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.verbField.name] = verb.map(JSONValue.string)
        fields[Self.targetField.name] = target
        fields[Self.handleField.name] = handle.map(JSONValue.string)
        fields[Self.frameIdField.name] = frameId.map(JSONValue.string)
        fields[Self.textField.name] = text.map(JSONValue.string)
        fields[Self.modeField.name] = mode.map(JSONValue.string)
        fields[Self.directionField.name] = direction.map(JSONValue.string)
        fields[Self.scrollAmountField.name] = scrollAmount?.wire
        fields[Self.toField.name] = to
        fields[Self.atField.name] = at
        fields[Self.fromField.name] = from
        fields[Self.imageField.name] = image.map(JSONValue.string)
        fields[Self.toAppField.name] = toApp.map(JSONValue.string)
        fields[Self.againField.name] = again.map(JSONValue.bool)
        fields[Self.stepsField.name] = steps
        fields[Self.appField.name] = app.map(JSONValue.string)
        fields[Self.frontField.name] = front.map(JSONValue.bool)
        fields[Self.secondsField.name] = seconds?.wire
        fields[Self.repeatCountField.name] = repeatCount?.wire
        fields[Self.intervalField.name] = interval?.wire
        fields[Self.holdingField.name] = holding.map(JSONValue.string)
        fields[Self.buttonField.name] = button.map(JSONValue.string)
        fields[Self.afterField.name] = after
        fields[Self.cleanupField.name] = cleanup
        return fields
    }
}

extension MacActions {
    static func actActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacActArgs.self,
                name: "act",
                availability: .accessibility, courier: .act, run: MacActArgs.verbs,
                toolClass: .write, reach: .person, capabilities: [.axInjection, .macControl, .toolCall],
                description: """
                    Act by name/visible ordinal against a fresh screen, or run up to 12 steps in order. A name needs no look first: the act \
                    reads the screen itself before it acts. To see the immediate result, use one app call with actions in order: \
                    [{action:"mac.act",args:{app:"TextEdit",verb:"scroll",direction:"down"}},{action:"mac.look",args:{app:"TextEdit",pixels:true}}]. \
                    Steps accept names, menu paths, key \
                    chords, {verb,target,text,mode}, or {verb,handle,frame_id}; handle steps re-resolve the recorded identity live, stopping \
                    when it disappears or changes; each reads/verifies afresh, stops on first failure and returns a receipt line. A trailing ? \
                    skips an absent optional target. Example: app:'TextEdit', front:true, steps:['Format > Make Plain \
                    Text','OK?','cmd+s',{verb:'type',target:'Save As',text:'~/Desktop/hello.txt'},'Save'] (a whole path typed into a save \
                    panel's name field places the folder and names the file; the file on disk is the proof it saved). Named controls use \
                    accessibility; unlabeled visual regions accept physical gestures only. For points, use \
                    at:{x,y}, or drag from:{x,y} to:{x,y}, in the delivered image’s pixels; image defaults to this conversation’s latest screen \
                    image. The receipt reports the mapped screen point; repeat/to_app do not apply to point acts. Named type defaults to \
                    replace; append preserves verified prior text and inserts exactly text at its verified end (include newlines). Unverifiable \
                    append refuses. type with at clicks there then types into the editor that takes focus. Targetless type uses current \
                    editable focus in replace mode, even with frame_id and no handle. An unreadable editor receives keys with an unverified \
                    receipt and a pixel look offered; unknown or noneditable focus refuses. A bare scroll targets the window’s main content. \
                    A named scroll can use a target whose enabled state is false or unknown. A handle act can name where its answer arrives: \
                    after:{expect:"answer",target:"<a readout handle from the same structured look's controls.readouts>"} verifies it when \
                    that readout changes and returns its new reading as answer.value; a change elsewhere verifies nothing. An exact \
                    type/replace with handle and frame_id can declare \
                    after:{expect:"text",value:"<lowercase UTF-8 SHA-256>"} and cleanup:{verb:"restore_text",when:"mismatch"}. \
                    Cleanup runs only on an observed mismatch while the same field still holds the write. Stop skips cleanup. \
                    Key chords post keys directly. repeat re-resolves each attempt and stops on ambiguity, drift, disappearance or time limit. \
                    holding wraps physical input in held keys/modifiers. Parameter help retains each gesture’s controls. With app behind, \
                    accessibility acts in the background; menus/keys/real input stop with needs_front unless the task explicitly requests \
                    front:true, which requests restoration of the previous front app afterward. Shotgun may bring the app forward. Requires Full Mac \
                    Accessibility app control; no per-call approval.
                    """
            ),
        ]
    }
}
