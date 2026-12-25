import PersistenceCore
import NativeAgentShared
// Blueprint: | `PartFace+Call.swift` | A face call's input to the door: its action and arguments, or, for `place`, the page and item it opens; `readsPlace` is one that only reads (a page or an item on one, never Home, whose items can act) |

extension PartFace.Call {
    public static let place = "page"

    public var input: [String: JSONValue] {
        if action == Self.place { return args.mapValues(JSONValue.init) }
        return ["action": .string(action), "args": .object(args.mapValues(JSONValue.init))]
    }

    public var readsPlace: Bool {
        guard action == Self.place, Set(args.keys).isSubset(of: ["page", "item"]), let page = args["page"]?.stringValue, !page.isEmpty else { return false }
        return AppDoorNames.resolve(page).split(separator: "/").first.map(String.init) != "home"
    }
}
