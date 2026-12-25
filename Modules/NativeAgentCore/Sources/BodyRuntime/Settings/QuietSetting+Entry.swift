import PersistenceCore
// Blueprint: | `QuietSetting+Entry.swift` | `SettingEntry`: one setting as `setting.get` reads it and `setting.set` writes it |

struct SettingEntry: DoorThing {
    static let kind = "setting"
    static let identity = "setting"

    let setting: String
    let label: String
    let page: String
    var value: JSONValue?
    var kind: String?
    var choices: [String]?
    var writable: Bool?
    var ownerOnly: Bool?
    var refusal: String?
    var note: String?
    var changed: Bool?
    var newValue: JSONValue?
    var oldValue: JSONValue?
    var shownOn: String?
    var detail: String?
    var undoUnavailable: String?
    var userRequest: String?
    var surfacesChanged: [String]?
    var also: [String: JSONValue]?

    init(_ setting: QuietSetting) {
        self.setting = setting.id
        label = setting.label
        page = setting.page
    }

    mutating func take(_ written: [String: JSONValue]) {
        var rest = written
        detail = rest.removeValue(forKey: "detail")?.stringValue
        undoUnavailable = rest.removeValue(forKey: "undo_unavailable")?.stringValue ?? undoUnavailable
        surfacesChanged = rest.removeValue(forKey: "surfaces_changed")?.arrayValue?.compactMap(\.stringValue)
        also = rest.isEmpty ? nil : rest
    }
}
