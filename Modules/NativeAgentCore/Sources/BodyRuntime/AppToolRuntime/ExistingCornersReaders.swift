import Foundation
import MacNerves
import PersistenceCore
import SenseCore
import NativeAgentCore
// Blueprint: | `ExistingCornersReaders.swift` | Resolve source addresses and check read evidence |

enum ExistingCornersReaders {
    static func route(_ corner: SenseCorner, _ address: String?, turn: Turn?) throws -> (String, [String: JSONValue]) {
        var input: [String: JSONValue] = ["raw": .bool(true)]
        // Plain addresses are paths/apps/URLs; JSON retains the raw route's arguments exactly.
        if let address, address.hasPrefix("{") {
            guard case .object(let fields) = try JSONValue.parse(Data(address.utf8)) else {
                throw SenseFailure(code: "bad_output", message: "A reader address must be an argument object.")
            }
            input.merge(fields) { _, new in new }
            input["raw"] = .bool(true)
        }
        switch corner {
        case .app(let bundleID):
            if bundleID != "*" { input["app"] = .string(bundleID) }
            else if input["app"] == nil, let address, !address.hasPrefix("{") { input["app"] = .string(address) }
            return ("screen", input)
        case .fileKind:
            if input["path"] == nil, let address, !address.hasPrefix("{") { input["path"] = .string(address) }
            guard input["path"]?.nonemptyString != nil else {
                throw SenseFailure(code: "source_unavailable", message: "A file sense needs a path.")
            }
            return (input["document"] == .bool(true) ? "read" : "read_file", input)
        case .site:
            guard ![.string("browser.text"), .string("browser.links")].contains(input["__sense_action"] ?? .null) else {
                throw SenseFailure(code: "source_unavailable", message: """
                    Visible browser material is supplied by its explicit read door; background work cannot drive the browser or substitute a Chrome tab.
                    """)
            }
            if input["__sense_action"] == .string("web.read") {
                guard input["url"]?.nonemptyString != nil else {
                    throw SenseFailure(code: "source_unavailable", message: "A fetched site read needs its requested URL.")
                }
                return ("read_page", input)
            }
            // Never navigate or acquire a different tab merely to read a site. Chrome resolves the existing tab exactly as today's route does.
            return ("browser.chrome_snapshot", input)
        case .stream(let id) where id == "mac.read":
            if input["path"] == nil, let address, !address.hasPrefix("{") { input["path"] = .string(address) }
            return ("read", input)
        case .stream(let id) where id == "web":
            if input["url"] == nil, let address, !address.hasPrefix("{") { input["url"] = .string(address) }
            return ("read_page", input)
        case .stream(let id) where id == "browser":
            return ("browser.read_text", input)
        case .stream(let id) where id == "connectors":
            if address == nil { return ("app", ["page": .string("connectors")]) }
            guard let actionID = input.removeValue(forKey: "action")?.nonemptyString,
                  let action = try AppActions.action(actionID, turn: turn), action.read,
                  connectorPages.contains(action.page), !action.tool.isEmpty else {
                throw SenseFailure(code: "unsupported", message: "A connector source needs an existing read action.")
            }
            if let args = input.removeValue(forKey: "args") {
                guard case .object(let fields) = args else {
                    throw SenseFailure(code: "bad_output", message: "Connector read arguments must be an object.")
                }
                input.merge(fields) { _, new in new }
            }
            for (from, to) in action.rename { if let value = input.removeValue(forKey: from) { input[to] = value } }
            input.merge(action.input) { _, new in new }
            input["raw"] = .bool(true)
            return (action.tool, input)
        default:
            throw SenseFailure(code: "unsupported", message: "There is no existing reader for \(corner.key).")
        }
    }

    static let connectorPages: Set<String> = ["mail", "calendar", "reminders", "notes", "contacts", "messages", "music"]

    static func requireReadable(_ result: JSONValue) throws {
        let reply = ToolResult(result)
        guard reply.hasReadEvidence() else {
            throw SenseFailure(code: "source_unavailable", message: "The original reader refused this read.")
        }
    }

    static func outputText(_ result: JSONValue) throws -> String {
        if case .string(let text) = result { return text }
        return try result.serialize(pretty: false)
    }

    static func documentText(_ result: JSONValue) throws -> String {
        let reply = ToolResult(result)
        // This reader requires explicit ok:true as well as read evidence; outcome alone cannot attest that flag.
        guard reply.hasReadEvidence(), case .object(let object) = reply.payload, object["ok"] == .bool(true) else {
            throw SenseFailure(code: "source_unavailable", message: try outputText(reply.payload))
        }
        if case .string(let text)? = object["text"] { return text }
        if case .object(let output)? = object["output"], case .string(let text)? = output["text"] { return text }
        throw SenseFailure(code: "bad_output", message: "The document reader returned no text.")
    }
}
