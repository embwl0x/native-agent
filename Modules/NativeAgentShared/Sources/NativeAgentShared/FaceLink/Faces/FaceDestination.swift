import Foundation
// Blueprint: | `FaceDestination.swift` | Destination identity, target item and notification page routes |

public struct FaceDestination: Codable, Sendable, Equatable {
    public var page: String
    public var item: String?
    public var session: String?
    public var message: String?
    public var passage: String?
    public init(page: String, item: String?, session: String?, message: String?, passage: String? = nil) {
        self.page = page
        self.item = item
        self.session = session
        self.message = message
        self.passage = passage
    }

    public init?(notificationPageRoute route: String) {
        guard case .page(let rawPage, let item)? = FaceLink("page:" + route) else { return nil }
        var name = rawPage.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("sidebar:") { name.removeFirst("sidebar:".count) }
        guard !name.isEmpty else { return nil }
        let page = switch name.lowercased() {
        case "activity": "today"
        case "inboxpolicy": "inbox"
        case "memory-proposals", "memory_proposals": "memory_proposals"
        case "foundry": "capabilities"
        case "dream", "rem": "dreams"
        case "observatory", "cognitive_observatory": "cognition"
        case "doctor", "logs", "inspector", "turn_inspector", "readout": "diagnostics"
        default: name
        }
        self.init(page: page, item: item, session: nil, message: nil)
    }
}
