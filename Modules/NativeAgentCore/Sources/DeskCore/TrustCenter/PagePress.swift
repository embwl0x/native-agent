import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `PagePress.swift` | `SetOff`: what a step sets off (nothing, sends, buys, deletes, signs in, cannot tell) and the class it has; `PagePress`: the terms of one press on a page, which its card says and a yes to it holds for |

public enum SetOff: String, CaseIterable, Sendable {
    case nothing
    case sends
    case buys
    case deletes
    case signsIn = "signs_in"
    case cannotTell = "cannot_tell"

    var capabilities: CapabilitySet {
        switch self {
        case .nothing: []
        case .sends, .signsIn, .cannotTell: [.externalSend, .networkWrite]
        case .buys: [.money, .networkWrite]
        case .deletes: [.destructive, .networkWrite]
        }
    }

    public var words: String {
        switch self {
        case .nothing: "sets off nothing outside this page"
        case .sends: "sends something out"
        case .buys: "buys, pays, orders or books something"
        case .deletes: "deletes something or can't be undone"
        case .signsIn: "signs in or out, gives access or accepts terms"
        case .cannotTell: "may set off something the page doesn't show"
        }
    }
}

public struct PagePress: Sendable, Equatable {
    public static let key = "__press"
    public static let asks = "press_terms"

    public let does: SetOff
    public let origin: String, page: String
    public let control: String, role: String, row: String?, onto: String?
    public let identity: String?, ontoIdentity: String?, ontoRole: String?
    public let total: String?
    public let holds: String
    public let tab: Int64
    public let read: String?
    public let why: String?

    public init(does: SetOff, origin: String, page: String, control: String, role: String, row: String?, identity: String?,
                onto: String?, ontoIdentity: String?, ontoRole: String?, total: String?,
                holds: String, tab: Int64, read: String?, why: String?) {
        self.does = does; self.origin = origin; self.page = page; self.control = control; self.role = role; self.row = row; self.onto = onto
        self.identity = identity; self.ontoIdentity = ontoIdentity; self.ontoRole = ontoRole
        self.total = total; self.holds = holds; self.tab = tab; self.read = read; self.why = why
    }

    public init?(tool: String, input: [String: JSONValue]) {
        guard ToolNameAliases.canonical(tool).hasPrefix("browser.chrome_"), let fields = input[Self.key]?.objectValue,
              let does = fields["does"]?.stringValue.flatMap(SetOff.init(rawValue:)), does != .nothing,
              let origin = fields["origin"]?.stringValue, let page = fields["page"]?.stringValue,
              let control = fields["control"]?.stringValue, let role = fields["role"]?.stringValue,
              let holds = fields["holds"]?.stringValue, let tab = fields["tab"]?.nonnegativeInt64 else { return nil }
        self.init(does: does, origin: origin, page: page, control: control, role: role, row: fields["row"]?.stringValue,
                  identity: fields["identity"]?.stringValue, onto: fields["onto"]?.stringValue,
                  ontoIdentity: fields["ontoIdentity"]?.stringValue, ontoRole: fields["ontoRole"]?.stringValue,
                  total: fields["total"]?.stringValue, holds: holds, tab: tab, read: fields["read"]?.stringValue, why: fields["why"]?.stringValue)
    }

    public var fields: JSONValue {
        var fields: [String: JSONValue] = ["does": .string(does.rawValue), "origin": .string(origin), "page": .string(page),
            "control": .string(control), "role": .string(role), "holds": .string(holds), "tab": .int(tab)]
        fields["row"] = row.map(JSONValue.string)
        fields["identity"] = identity.map(JSONValue.string)
        fields["onto"] = onto.map(JSONValue.string)
        fields["ontoIdentity"] = ontoIdentity.map(JSONValue.string)
        fields["ontoRole"] = ontoRole.map(JSONValue.string)
        fields["total"] = total.map(JSONValue.string)
        fields["read"] = read.map(JSONValue.string)
        fields["why"] = why.map(JSONValue.string)
        return .object(fields)
    }

    public var site: String {
        let host = origin.components(separatedBy: "://").last ?? origin
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public var title: String {
        switch does {
        case .nothing: "Press on \(site)"
        case .sends: "Send on \(site)"
        case .buys: "Order from \(site)" + (total.map { ", " + $0 } ?? ", total unknown")
        case .deletes: "Delete or change for good on \(site)"
        case .signsIn: "Sign in or out, give access or accept terms on \(site)"
        case .cannotTell: "Press on \(site), effect unknown"
        }
    }

    public var says: String {
        var said = title + (onto.map { ": I drag “\(control)” onto “\($0)”" } ?? ": I press “\(control)”")
        if does == .buys, total == nil { said += "; I can't read a total on the page" }
        if does == .cannotTell { said += "; I can't tell from the page what that sets off" }
        return said + (why.map { " (\($0))" } ?? "")
    }
}
