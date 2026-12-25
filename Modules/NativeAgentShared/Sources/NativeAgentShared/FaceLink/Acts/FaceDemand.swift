import Foundation
// Blueprint: | `FaceDemand.swift` | Typed on-demand renderer reading, the feed key that belongs to one view's own search, which readings are a look that ends while its pane is folded, and `line`, a view seen as the line it rests as, which is no look and holds its reads |

public enum FaceDemand: Codable, Sendable, Equatable {
    case key(FaceKey)
    case pageAhead(String)
    case line(String)
    case composer(session: String)
    case palette(view: UUID)
    case palettePassages(view: UUID, query: String)
    case sessionSearch(view: UUID, query: String)
    case agentScreen(room: String, scope: String?)

    public var isLook: Bool {
        switch self {
        case .key(.page), .key(.senseView): true
        default: false
        }
    }

    public var viewKey: FaceKey? {
        switch self {
        case .palette(let view): .palette(view)
        case .palettePassages(let view, _): .palettePassages(view)
        case .sessionSearch(let view, _): .sessionSearch(view)
        case .key, .pageAhead, .line, .composer, .agentScreen: nil
        }
    }
}
