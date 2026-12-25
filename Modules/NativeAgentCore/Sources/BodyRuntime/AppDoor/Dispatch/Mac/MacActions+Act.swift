import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActions+Act.swift` | One admitted Mac act and compound steps; an act or batch may name one of the app's windows by title |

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
        double_click, triple_click, right_click, hover, move, hold or scroll. The point is on the window the picture drew there, or a pop-up it showed.
        """))])
    private static let fromSchema = ToolSchema.obj(point + [("description", .string("""
        For drag by point: where it starts, in pixels of the image; give `to` as a point too.
        """))])
    private static let imageSchema = ToolSchema.strSchema("""
        The screen observation's reference (frame_id and image.id are the same). With at/from: its delivered image's pixels. Omitted: the \
        latest coordinate image from a screen look this session. For an act result crop, use its explicit image ID. A resized, replaced or closed window, changed controls, and missing \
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
        return), click for a named control. double_click, triple_click (selects a line or paragraph) and right_click are the real mouse gestures. go_to_folder points an open or save panel at \
        text. Use target to tell panels apart.
        """)
    static let targetField = DoorFieldDescriptor("target", ToolSchema.obj([
            ("anyOf", .array([ToolSchema.strSchema(), screenAddress])),
            ("description", .string("""
                Omit for one file panel, main scroll or type into focus. Otherwise the name as the screen \
                shows it, or the complete target object returned by that screen (handle/frame_id or a native-surface address). \
                For hold, `key w d` holds W and D simultaneously for seconds. For key, a space-separated sequence remains \
                sequential and `key:36` uses physical key code 36.
                """)),
        ]), required: false)
    static let handleField = DoorFieldDescriptor.string("handle", "Exact control from screen structured:true, with its frame_id (omitted: the latest look). Supports "
        + MacFourVerbs.selectionVerbs.joined(separator: ", ") + """
         on that same live element (press aliases click). Only scroll accepts direction and scroll_amount. A handle \
        takes no point, drag, holding or repeat options; button right means right_click. It lasts until a newer look or act replaces its frame; one that is only a \
        place among several alike lasts 3 minutes.
        """)
    static let frameIdField = DoorFieldDescriptor.string("frame_id", """
        The screen observation's reference, shared by handles and image pixels; image is an alias. \
        Handles from an earlier frame are refused; the latest look or act has the current ones.
        """)
    static let textField = DoorFieldDescriptor.string("text", "For `type`: the literal text. Append adds exactly this text; include a newline when needed. For `go_to_folder`: the folder.")
    static let valueField = DoorFieldDescriptor.string("value", "Literal text when text is omitted, as in a step.")
    static let modeField = DoorFieldDescriptor.choice("mode", ["replace", "append"], """
        For named `type`: replace (default) keeps form-fill behavior and may replace the whole value; append inserts at the \
        verified end, preserves prior text, and never sets the whole value. Append requires a named accessibility text \
        target and verified contents/end; otherwise it refuses. Omit or use replace for other verbs.
        """)
    static let directionField = DoorFieldDescriptor.choice("direction", scrollDirections,
        "For `scroll`: which way to move. Left/right sends horizontal wheel input.")
    static let scrollAmountField = DoorFieldDescriptor.int("scroll_amount", """
        For scroll: how many lines one wheel flick moves, as far as needed. Omit or use 0 for the default, three lines for a handle. \
        Other handle verbs require omission. A positive amount requests wheel input.
        """, minimum: 0, maximum: MacScrollEvent.maxLines)
    static let toField = DoorFieldDescriptor("to", ToolSchema.obj([("anyOf", .array([ToolSchema.strSchema(), ToolSchema.obj(point)])), ("description", .string("""
        For `drag`: the named/numbered destination. A displayed canvas is also a target: drag from 'left side of canvas' to \
        'right side of canvas', or use top/bottom corners. Move, hover, pointer hold and scroll also accept canvas; fresh \
        geometry checks stay automatic. With `from`, a point {x, y} in the same image's pixels.
        """))]), required: false)
    static let atField = DoorFieldDescriptor("at", atSchema, required: false)
    static let fromField = DoorFieldDescriptor("from", fromSchema, required: false)
    static let imageField = DoorFieldDescriptor("image", imageSchema, required: false)
    static let toAppField = DoorFieldDescriptor.string("to_app", """
        Drag destination in another running app, e.g. Mail. Both apps stay where they are; the window dropped on is slid \
        clear if another covers the drop point, and put back after. \
        Missing/ambiguous app or target, a drop point still covered, or crossing a password field stops the drag and nothing is dropped: follow the \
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
                The flow reads the window fresh for each step, says what came of the last and of any that did not land, and stops on the first failure or at a step \
                whose effect is not known, kept steps included. Waiting is part of the flow: any step may add until:"<text>" (within: \
                seconds, only beside until, default 5; it waits at most 15) and the next step runs once that text is on the movement's \
                window; {verb:"wait", until:"<text>", within?} only waits and takes nothing else. Text not seen in time, or that window \
                closed or no longer selected, stops the flow there; a longer wait is mac.wait after the act. A step takes no after. With steps, top-level verb/target/mode are ignored; \
                each step chooses its own mode (replace by default), and app/front apply to all.
                """)),
            ("items", ToolSchema.obj([("anyOf", .array([
                ToolSchema.obj([("type", .string("string"))]),
                ToolSchema.obj([
                    ("type", .string("object")),
                    ("additionalProperties", .bool(false)),
                    ("properties", ToolSchema.obj([
                        ("verb",
                            ToolSchema.strSchema(MacFourVerbs.actionVerbs.joined(separator: ", ")
                            + ". The same verbs and synonyms as a single act, or wait: a step that only waits for until.")),
                        ("until", ToolSchema.strSchema("""
                            Text the window shows when this step has done its part: after the step's input the flow waits until \
                            the text is on the window, then runs the next step.
                            """)),
                        ("within", ActionDescriptor.numSchema("Only beside until: seconds it may wait, default 5; a step waits at most 15.")),
                        ("handle", ToolSchema.strSchema("""
                            Control identity from structured screen, with frame_id here or inherited from the call. Supports \
                            the same handle verbs as a single act. Only scroll takes direction (or to) and scroll_amount. \
                            A handle step takes no named target, point or holding; button right means right_click.
                            """)),
                        ("target", ToolSchema.strSchema("""
                            The name, as the screen shows it. Required for append; omit for one panel, main scroll, \
                            replace-mode type into editable focus, a handle selection, or when at/from gives a point.
                            """)),
                        ("to", ToolSchema.obj([("anyOf", .array([ToolSchema.strSchema(), ToolSchema.obj(point)])), ("description",
                            .string("For drag: the named destination, or with `from` a point {x, y} in image pixels. For a handle scroll: an alias for direction."))])),
                        ("direction", ToolSchema.enumStringSchema(scrollDirections,
                            "For any scroll: which way to move. Defaults to down.")),
                        ("scroll_amount", ToolSchema.intSchema(
                            "For any scroll: wheel magnitude in lines. Omit or use 0 for the default.",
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
        Optional: act in this app's window (\"TextEdit\", \"Mail\"), from behind the user's own window: clicks, typing, keys, \
        menus, scrolls and drags all reach it there, and the user's front app, pointer and keyboard stay theirs. An app that is \
        not open is opened behind first and the act runs once it has landed; the result says when it launched the app. \"Dock\" presses the Dock's item target names; right_click opens that item's menu.
        """)
    static let windowField = DoorFieldDescriptor.string("window", """
        Title in app (default front app) or latest look's frame_id. The act and its steps stay in that window and document.
        """)
    static let frontField = DoorFieldDescriptor.bool("front", """
        Only when the task asks for the user to see it: with app, bring that app forward as mac.go does, then act, and leave it \
        in front. No act needs it.
        """)
    static let secondsField = DoorFieldDescriptor.number("seconds", """
        For hover or hold: duration up to 10 seconds. For drag: paced travel duration, bounded 0.08–2 seconds; 0 or \
        omission uses 0.24 seconds. Drag duration controls movement, not two endpoint pauses.
        """, minimum: 0, maximum: 10)
    static let repeatCountField = DoorFieldDescriptor.int("repeat", """
        Optional bounded burst count. Key bursts keep one look and check live focus at emission. Named repeats resolve \
        the target against their current observation. Planning and real elapsed execution are capped at 30 seconds.
        """, minimum: 1, maximum: 12)
    static let intervalField = DoorFieldDescriptor.number("interval", "Optional pause between repeated attempts.", minimum: 0, maximum: 2)
    static let holdingField = DoorFieldDescriptor("holding", holdingSchema, required: false)
    static let buttonField = DoorFieldDescriptor("button", buttonSchema, required: false)
    static let afterField = DoorFieldDescriptor("after", .object([
        "description": .string("""
            Declare once for the whole act, steps or repeat. The easy form is plain text: after:"Saved" means that text is on the window the \
            act was admitted for, after the act; a number is read as its text. Omit native surface targets. Only plain text allows again:true. With a top-level handle, omit front:true. \
            text checks the complete value at final keyboard \
            focus or a named editor or readout handle. answer checks for change at a named readout. Use handles from the same look. \
            The reading is in answer.value. Secret text is unavailable.
            """),
        "anyOf": .array([
            .object(["type": .string("string"), "minLength": .int(1), "description": .string("Text that is on the act's window after the act.")]),
            .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("expect"), .string("target")]),
                "properties": ToolSchema.obj([
                    ("expect", ToolSchema.enumStringSchema(["answer"])),
                    ("target", ToolSchema.strSchema("A readout handle from the act's own look (detail.controls.readouts), other than the acted handle.")),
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
                    ("target", ToolSchema.strSchema("Omit for final keyboard focus. With cleanup use the acted field.")),
                    ("within_ms", ToolSchema.intSchema("Optional settling budget.", minimum: 0, maximum: MacActClosedLoop.maxWaitMs)),
                ]),
            ]),
            .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("expect")]),
                "properties": ToolSchema.obj([
                    ("expect", ToolSchema.enumStringSchema(["text"])),
                    ("text", ToolSchema.strSchema("The expected complete text, written plainly. On one type that replaces by handle, omit it: the text typed is expected.")),
                    ("target", ToolSchema.strSchema("Omit for final keyboard focus. With cleanup use the acted field.")),
                    ("within_ms", ToolSchema.intSchema("Optional settling budget.", minimum: 0, maximum: MacActClosedLoop.maxWaitMs)),
                ]),
            ]),
        ]),
    ]), required: false)
    static let cleanupField = DoorFieldDescriptor("cleanup", .object([
        "type": .string("object"), "additionalProperties": .bool(false),
        "description": .string("Only on one exact type/replace with after. Restore the prior AXValue once on observed mismatch if the field still holds the write and Stop has not arrived."),
        "required": .array([.string("verb"), .string("when")]),
        "properties": ToolSchema.obj([
            ("verb", ToolSchema.enumStringSchema(["restore_text"])),
            ("when", ToolSchema.enumStringSchema(["mismatch"])),
            ("target", ToolSchema.strSchema("Optional. Use the deed's same handle.")),
            ("reversible_only", .object(["type": .string("boolean"), "const": .bool(true)])),
        ]),
    ]), required: false)
    static let doorFields: [DoorFieldDescriptor] = [verbField, targetField, handleField, frameIdField, textField, valueField, modeField, directionField, scrollAmountField, toField, atField, fromField, imageField, toAppField, againField, stepsField, appField, windowField, frontField, secondsField, repeatCountField, intervalField, holdingField, buttonField, afterField, cleanupField]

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
    let window: String?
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
        let written = try door.string(Self.textField)
        let valued = try door.string(Self.valueField)
        text = written ?? valued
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
        window = try door.string(Self.windowField)
        front = try door.bool(Self.frontField)
        seconds = try door.numberLiteral(Self.secondsField)
        repeatCount = try door.numberLiteral(Self.repeatCountField)
        interval = try door.numberLiteral(Self.intervalField)
        holding = try door.string(Self.holdingField)
        button = try door.string(Self.buttonField)
        after = try door.value(Self.afterField)
        cleanup = try door.value(Self.cleanupField)
        if case .object(let expected)? = after, expected["expect"] == .string("text"), expected["text"] == nil, expected["value"] == nil,
           !(verb == "type" && handle != nil && [nil, "", "replace"].contains(mode) && text != nil && (steps == nil || steps == .null)) {
            throw DoorDecodeError(path: "after.text",
                accepted: "the expected text (it may be left out only on one type into a handle that replaces, where the text typed is expected; "
                    + "a type at the keyboard focus inserts at the caret, so to replace there press cmd+a first)")
        }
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
        fields[Self.windowField.name] = window.map(JSONValue.string)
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
                name: "act", answers: MacActed.self,
                availability: .accessibility, courier: .act, run: MacActArgs.verbs,
                toolClass: .write, reach: .person, capabilities: [.axInjection, .macControl, .toolCall],
                description: """
                    Act by name or visible ordinal, or run up to 12 steps in order. The act takes or reuses a current look and includes the \
                    view after input. came says what the act came to, done, not done or not known, with one sentence of what was seen: the window, sheet, \
                    field, selection or saved file. room, said once, is what is different for the user because of my hand and what of mine is still open. \
                    A name that is not on screen is reached when what once made it \
                    appear was seen to open a place and did nothing else (detail.went_through names the presses); if a step on the way ever did more, it is \
                    named and nothing is pressed. A name found nowhere there that is exactly one menu command presses that command, and the words say which. A declared after is \
                    what came answers. Without a met check the result can carry a crop in detail.result_image, named in one line as \
                    "Picture <id>: <width>×<height> of <area>, screen (x, y) w×h"; a point (ix, iy) in it is screen (x + ix*w/width, \
                    y + iy*h/height), and at:{x,y} with image:<id> takes its pixels as they are. Pictures reach only the agent; reply.attach {image:<id>} shows one to the \
                    user. detail.frame_id is the latest look to act on next. Steps accept \
                    names, menu paths, key chords, {verb,target,text,mode}, or {verb,handle,frame_id}. Handles are checked live, and a batch \
                    stops on the first failure or at a step whose effect is not known; came is the last step's, and a step that did not land has its own line. Any step may add \
                    until:"<text>" (within: seconds, default 5, waits at most 15): the flow waits until that text is on the window before the next \
                    step, and {verb:'wait',until} only waits; text not seen in time stops the flow there. A trailing ? \
                    skips an absent optional target. Example: app:'TextEdit', steps:['Format > Make Plain \
                    Text','OK?',{verb:'key',target:'cmd+s',until:'Save As'},{verb:'go_to_folder',text:'~/Desktop'},{verb:'type',target:'Save As',text:'hello.txt'},'Save'] \
                    (typing is always literal; detail.saved_file says whether the file was written, and where). Named controls use \
                    accessibility; unlabeled visual regions accept physical gestures only. For points, use \
                    at:{x,y}, or drag from:{x,y} to:{x,y}, in the delivered image’s pixels; image defaults to this conversation’s latest look \
                    image. Pass the explicit image ID for a result crop. The receipt reports the mapped screen point; repeat/to_app do not apply to point acts. Named type defaults to \
                    replace; append preserves verified prior text and inserts exactly text at its verified end (include newlines). Unverifiable \
                    append refuses. type with at clicks there then types into the editor that takes focus. Targetless type uses current \
                    editable focus in replace mode, even with frame_id and no handle. An unreadable editor receives keys and the result \
                    reports what was seen after them. Unknown or noneditable focus refuses. A bare scroll targets the window’s main content. \
                    A named scroll can use a target whose enabled state is false or unknown. Declare after once for the whole act, steps or repeat. \
                    The easy form is plain text: after:"Saved" checks that text is on the act's window after the act. \
                    {expect:"text",text:"<the complete text>"} (or value:"<its lowercase SHA-256>") checks the complete text at final keyboard focus or a target handle. \
                    {expect:"answer",target:"<detail.controls.readouts handle>"} checks for change there. Read answer.value. Only an exact \
                    type/replace can add cleanup:{verb:"restore_text",when:"mismatch"} while that field still holds the write. Stop skips cleanup. \
                    Key bursts keep one look through emission and include the observation after the burst. Each emission checks live focus \
                    and ownership. Named repeats re-resolve targets and stop on ambiguity, drift, disappearance or time limit. \
                    holding wraps physical input in held keys/modifiers. Parameter help retains each gesture’s controls. An act with app reaches \
                    that app's window from behind the user's own: clicks, keys, menus, scrolls and drags go to the window itself, and no act \
                    brings an app forward unless front:true asks for the user to see it, which leaves it in front. Only hover, move, a key \
                    with no app named, and a point on the menu bar, the Dock or Mission Control use the screen the user is on. window names \
                    another of the app's windows by title, as the look names them. Requires Full Mac \
                    Accessibility app control; no per-call approval.
                    """
            ),
        ]
    }
}
