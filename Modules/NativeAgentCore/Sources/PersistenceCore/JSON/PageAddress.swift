import Foundation
import NativeAgentShared
// Blueprint: | `PageAddress.swift` | A face link as an identity only for the kind that lives there |

package enum PageAddress {
    package static let make = "page:make/"
    private static let pages = [
        "piece": "make", "desk_item": "desk", "queue_item": "desk", "helper": "bots",
        "conversation": "chat", "inbox_note": "inbox", "approval": "inbox", "agent": "agents",
        "file": "files", "contact": "contacts", "calendar": "calendar", "reminder": "reminders",
        "copy": "copy", "pane": "pane", "setting": "settings",
        "ability": "tools", "connector": "connectors", "provider": "providers", "diary_night": "dreams"
    ]
    private static let rows = [
        "job": ["desk": "execution:"], "self_document": ["personality": "document:"],
        "agent": ["home": "agent/", "connectors": "agent-connection:"], "check": ["diagnostics": "doctor:"],
        "entity": ["knowledge": "entity:"], "contact": ["knowledge": "contact:"]
    ]

    package static func item(_ raw: String, on page: String) -> String {
        guard case .page(let named, let item?)? = FaceLink(raw), AppDoorNames.resolve(named) == page else { return raw }
        return item
    }

    package static func versionedPiece(_ raw: String) -> (ref: String, version: Int)? {
        guard case .page("desk", let item?)? = FaceLink(raw),
              let ref = PageFaceKey.madeRef(item), let version = PageFaceKey.madeVersion(item) else { return nil }
        return (ref, version)
    }

    package static func id(_ raw: String, kind: String) -> String {
        guard raw.contains(":"), let link = FaceLink(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return raw }
        switch link {
        case .chat(let id) where kind == "conversation": return id
        case .approval(let id) where kind == "approval": return id
        case .card(let id) where kind == "inbox_note": return id
        case .dream(let id) where kind == "diary_night": return id
        case .page(let named, let item?) where !item.hasPrefix("page:"):
            let page = AppDoorNames.resolve(named)
            if page == "desk", kind == "piece", PageFaceKey.madeVersion(item) == nil { return PageFaceKey.madeRef(item) ?? raw }
            if page == "memories" {
                switch MemoriesFaceTarget(row: item) {
                case .memory(let id)? where kind == "memory": return id
                case .proposal(let id)? where kind == "memory_proposal": return id
                case nil where kind == "memory": return item
                default: return raw
                }
            }
            if page == "pane", let pane = PageFaceKey.paneParts(page + "/" + item) {
                return kind == "piece" && pane.session == PageFaceKey.shelf ? pane.id : raw
            }
            if kind == "setting", item.hasPrefix(page + ".") { return item }
            if let prefix = rows[kind]?[page], item.hasPrefix(prefix) {
                return item.count > prefix.count ? String(item.dropFirst(prefix.count)) : raw
            }
            if page == "bots", let entry = DocumentSubject.helperRun(item) { return kind == "reply" ? entry : raw }
            return pages[kind] == page ? item : raw
        default: return raw
        }
    }
}
