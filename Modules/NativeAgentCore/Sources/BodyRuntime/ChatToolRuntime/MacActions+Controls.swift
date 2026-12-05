import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActions+Controls.swift` | Clipboard, menus and Mac navigation |

private struct MacClipboardReadArgs: MacWireArgs {
    static let maxCharsField = DoorFieldDescriptor.int("max_chars", """
        Maximum characters of clipboard text to return. Default 8000, clamped to 0-32000. Use 0 for types and original text \
        length only, with no text or redaction details returned; otherwise chars is the redacted text length. The result \
        says whether it cut.
        """)
    static let doorFields: [DoorFieldDescriptor] = [maxCharsField]

    let maxChars: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        maxChars = try door.numberLiteral(Self.maxCharsField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.maxCharsField.name] = maxChars?.wire
        return fields
    }
}

private struct MacMenuArgs: MacWireArgs {
    static let appField = DoorFieldDescriptor.string("app", """
        Optional: read this running app's menu bar instead of the frontmost app's, without activating it. Defaults to \
        whatever is in front.
        """)
    static let findField = DoorFieldDescriptor.string("find", """
        Optional: words or a path (\"Import Timeline\", \"File › Import › Timeline…\"). Answers the paths holding every \
        word instead of the whole bar, and `found`: up to three items with exactly that name or path, each with its \
        shortcut.
        """)
    static let doorFields: [DoorFieldDescriptor] = [appField, findField]

    let app: String?
    let find: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        app = try door.string(Self.appField)
        find = try door.string(Self.findField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.appField.name] = app.map(JSONValue.string)
        fields[Self.findField.name] = find.map(JSONValue.string)
        return fields
    }
}

private struct MacMenuPressArgs: MacWireArgs {
    static let pathField = DoorFieldDescriptor("path", ToolSchema.obj([
            ("description", .string("""
                The menu path to press: one string, e.g. \"File › Export › PDF…\" or \"Edit > Find > Find Next\", or the levels \
                as a list of titles [\"File\", \"Export\", \"PDF…\"] (one press, not one per entry).
                """)),
            ("anyOf", .array([
                ToolSchema.obj([("type", .string("string"))]),
                ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.obj([("type", .string("string"))])), ("minItems",
                    .int(1))]),
            ])),
        ]), required: true)
    static let appField = DoorFieldDescriptor.string("app", """
        Optional: press in this running app's menu bar instead of the frontmost app's. Defaults to whatever is in front.
        """)
    static let doorFields: [DoorFieldDescriptor] = [pathField, appField]

    let path: DoorStringOrList
    let app: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.stringOrList(Self.pathField)!
        app = try door.string(Self.appField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = path.wire
        fields[Self.appField.name] = app.map(JSONValue.string)
        return fields
    }
}

private struct MacClipboardWriteArgs: MacWireArgs {
    static let textField = DoorFieldDescriptor.string("text", "The text to place on the clipboard.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [textField]

    let text: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        text = try door.requiredString(Self.textField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.textField.name] = JSONValue.string(text)
        return fields
    }
}

private struct MacGoArgs: MacWireArgs {
    static let nameField = DoorFieldDescriptor.string("name", """
        An app name, a file/folder path (~ allowed), an http/https URL, or an x-apple.systempreferences: pane link.
        """, required: true)
    static let frontField = DoorFieldDescriptor.bool("front", """
        Only when the task explicitly asks to bring it forward: switch the screen to this destination. Defaults to false, \
        which opens it behind.
        """)
    static let doorFields: [DoorFieldDescriptor] = [nameField, frontField]

    let name: String
    let front: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        name = try door.requiredString(Self.nameField)
        front = try door.bool(Self.frontField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.nameField.name] = JSONValue.string(name)
        fields[Self.frontField.name] = front.map(JSONValue.bool)
        return fields
    }
}

extension MacActions {
    static func controlReads() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacClipboardReadArgs.self,
                name: "clipboard_read",
                availability: .accessibility, run: MacClipboardReadArgs.control,
                toolClass: .read, reach: .person,
                description: """
                    Read what is on this Mac's clipboard right now, as text. Read-only: it leaves the clipboard and the screen unchanged.Lines \
                    that are themselves a secret — a password, an API key, a one-time code, a card number, a recovery phrase — come back as \
                    \"[redacted: <reason>]\" and are listed under `redactions`; that is redaction, not an empty clipboard, and re-reading will \
                    not reveal them. Non-text contents (an image, a file, an app's own flavor) are reported by type and size under `types` — \
                    the bytes are never returned. Concealed or transient clipboard content returns no text or text length, with a note saying why. \
                    A clipboard change during the read returns clipboard_unavailable without a snapshot. \
                    Available only when Full Mac is active with the Accessibility category enabled.
                    """
            ),
            ActionDescriptor(MacMenuArgs.self,
                name: "menu",
                availability: .accessibility, run: MacMenuArgs.control,
                toolClass: .read, reach: .person,
                description: """
                    List an app's menu bar as nameable paths — \"File › Export › PDF…\", \"Edit › Find › Find Next\". This is the cheapest \
                    deterministic route to anything an app can do: no coordinates, no scrolling, no guessing which toolbar icon means export. \
                    Read-only, and it does not open any menu — the paths come from the app's published accessibility tree whether or not a menu \
                    is drawn. Bounded: three levels deep, capped in item count, one walk (the result says if a bound cut it). Items that are \
                    greyed out are still listed with `enabled: false` — present but switched off in this state, which is different from absent. \
                    Press one with mac.menu_press. Available only when Full Mac is active with the Accessibility category enabled.
                    """
            ),
        ]
    }

    static func controlWrites() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacMenuPressArgs.self,
                name: "menu_press",
                availability: .accessibility, run: MacMenuPressArgs.control,
                toolClass: .write, reach: .person, capabilities: [.axInjection, .toolCall],
                description: """
                    Press one menu item by name, as the menu bar shows it: \"File › Export › PDF…\". Levels can be separated by ›, >, or /. \
                    This runs the app's own menu handler — the same thing that happens when a person picks it — so it can save, close, quit, or \
                    delete depending on what you name. A known path needs no `menu` read first, since the press reads the menu bar itself: \
                    an unknown path refuses and lists what is actually there, an ambiguous one refuses and names the candidates, and a disabled \
                    item refuses; use the cause and supplied remedy. Returns the screen after the press, so you see whether the intended thing \
                    happened. Needs active Full Mac Accessibility app control; there is no per-call approval.
                    """
            ),
            ActionDescriptor(MacClipboardWriteArgs.self,
                name: "clipboard_write",
                availability: .accessibility, run: MacClipboardWriteArgs.control,
                toolClass: .write, reach: .person, capabilities: [.clipboardWrite, .toolCall],
                description: """
                    Put text on this Mac's clipboard, replacing whatever was there. The next paste (⌘V) in any app will produce this text, and \
                    what was on the clipboard before is gone. It types nothing and clicks nothing by itself — to get the text into a document, \
                    paste it afterwards. Bounded at 100000 characters. The result reports how many characters were written and whether reading \
                    the clipboard back matched; the text itself is never echoed. Needs active Full Mac Accessibility app control; there is no \
                    per-call approval.
                    """
            ),
            ActionDescriptor(MacGoArgs.self,
                name: "go",
                availability: .accessibility, courier: .go, run: MacGoArgs.verbs,
                toolClass: .write, reach: .person, capabilities: [.macControl, .toolCall],
                description: """
                    Get to an app, file, folder, http/https URL, or System Settings pane link \
                    (x-apple.systempreferences:com.apple.wifi-settings-extension) through the canonical Mac-control owner, then read the fresh \
                    screen. Without front it opens or launches behind, activating nothing, and reads that app's window; act with app works \
                    there. While Shotgun is up it always goes in front. With front:true, only when the task explicitly asks to bring it \
                    forward, it switches the screen and activation is independently verified. File/URL opening is reported only as an accepted \
                    request unless the screen proves where it landed. Needs active Full Mac Accessibility app control; there is no per-call \
                    approval.
                    """
            ),
        ]
    }
}
