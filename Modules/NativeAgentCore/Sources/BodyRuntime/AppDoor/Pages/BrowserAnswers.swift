import DeskCore
import PersistenceCore
// Blueprint: | `BrowserAnswers.swift` | `BrowserAnswers`: what Chrome and the built-in browser say, told once in the structs their actions declare; a refusal, a question and a failure pass as they came |

struct BrowserSaid {
    let own: [String: JSONValue]

    subscript(key: String) -> JSONValue? { own[key].flatMap { $0 == .null ? nil : $0 } }
    func text(_ key: String) -> String? { self[key]?.stringValue }
    func flag(_ key: String) -> Bool? { self[key]?.boolValue }
    func whole(_ key: String) -> Int64? { self[key]?.strictInt64 }
    func number(_ key: String) -> Double? { self[key]?.finiteDoubleValue }
    func words(_ key: String) -> [String]? { self[key]?.arrayValue.map { $0.compactMap(\.stringValue) } }
    func said(_ key: String) -> BrowserSaid { BrowserSaid(own: self[key]?.objectValue ?? [:]) }
    func rows(_ key: String) -> [BrowserSaid]? { self[key]?.arrayValue.map { $0.compactMap(\.objectValue).map { BrowserSaid(own: $0) } } }
}

enum BrowserAnswers {
    private static let asGiven: Set<String> = ["remedy", "next", "next_call", "args", "input"]
    private static let verdictFields: Set<String> = ["status", "ok", "error", "error_code", "failure_code", "reason", "effects", "remedy", "read_only"]
    private static let pageFields = ["text", "sense_page", "raw", "image_pixels", "node_count"]

    static func spelled(_ given: [String: JSONValue]) -> [String: JSONValue] {
        var own: [String: JSONValue] = [:]
        for (key, value) in given where value != .null && key != "navigationReadReturnedMs" {
            let name = AnswerName(key).stringValue
            if name != key, given[name] != nil { continue }
            own[name] = asGiven.contains(name) ? value : spelled(value)
        }
        return own
    }

    private static func spelled(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let fields): .object(spelled(fields))
        case .array(let items): .array(items.map { spelled($0) })
        default: value
        }
    }

    static func answer(_ actionId: String, _ result: JSONValue) throws -> JSONValue {
        guard case .object(let given) = result, given[PagePress.asks] == nil else { return result }
        var own = spelled(given)
        if own["loading"] != nil, BrowserSaid(own: own).said("page").said("rendering").flag("loaded") == true {
            own["loading"] = nil
            own["status"] = .string("complete")
        }
        let told = BrowserSaid(own: own)
        let verdict = told.own.filter { verdictFields.contains($0.key) }
        let failed = told.flag("ok") == false
        switch actionId {
        case "browser.status":
            return try BrowserStatus(told).answer(status: nil, verdict)
        case "browser.chrome_status", "browser.chrome_setup":
            return try ChromeStatus(told).answer(status: nil, verdict)
        case "browser.chrome_reload_extension":
            return told.flag("dry_run") == true ? try ChromeStatus(told).answer(status: nil, verdict)
                : try ChromeReloaded(told).answer(status: nil, verdict)
        case "browser.open_url", "browser.read_text", "browser.read_links", "browser.screenshot":
            guard !failed, told["error"] == nil else { return .object(told.own) }
            return try BrowserRead(told).answer(status: nil, verdict)
        case "browser.chrome_snapshot", "browser.chrome_look":
            guard pageFields.contains(where: { told[$0] != nil }) else { return .object(told.own) }
            return try ChromePage(told).answer(status: nil, verdict)
        default:
            guard told["outcome"] != nil || told["tab_closed"] != nil || (!failed && told["receipt"] != nil) else { return .object(told.own) }
            return try ChromeActed(told).answer(status: nil, verdict)
        }
    }
}

struct BrowserTab: DoorThing {
    static let kind = "tab"
    static let identity = "tab_id"

    let tabId: Int64
    let title: String?
    let url: String?
    let current: Bool?
    let audible: Bool?
    let mutedInfo: JSONValue?
    let lastCaptureError: JSONValue?

    init?(_ told: BrowserSaid) {
        guard let id = told.whole("tab_id") else { return nil }
        tabId = id
        title = told.text("title")
        url = told.text("url")
        current = told.flag("current")
        audible = told.flag("audible")
        mutedInfo = told["muted_info"]
        lastCaptureError = told["last_capture_error"]
    }

    static let argument = ThingArgument.nullable(ThingArgument.schema(BrowserTab.self, "Omit for this chat's tab, or give one of the NativeAgent group tabs."))
}

struct ReleasedTab: DoorAnswer {
    let tabId: Int64
    let title: String?
    let url: String?
    let reason: String?
    let at: String?

    init?(_ told: BrowserSaid) {
        guard let id = told.whole("tab_id") else { return nil }
        tabId = id
        title = told.text("title")
        url = told.text("url")
        reason = told.text("reason")
        at = told["at"]?.scalarText
    }
}

struct TabHandedOver: DoorAnswer {
    let waiting: String
    let detail: String
    let url: String?
    let cardId: String
    var knock: String?
    var knockError: String?
    var destinations: [String: String]?
}
