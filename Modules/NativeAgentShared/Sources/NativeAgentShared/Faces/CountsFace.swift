import Foundation
// Blueprint: | `CountsFace.swift` | `CountsFace`: what waits on the user, the newest news on Today by its title and how many more (`newsLine`; `words`: the one sign of what they don't know yet), what is still out, panel freshness and status values for the Mac face |

public struct CountsFace: FaceValue {
    public var waiting = WaitingFace()
    public var panels = PanelFreshnessFace()
    public var statuses = CountStatusValues()
    public var presence: PresenceFace?
    public var news: String?

    public init() {}

    public var words: String? { waiting.words ?? news }
}

public extension PartFace {
    var news: [Section] { sections.filter { $0.id == "asked" || $0.id == "changed" } }

    var newsLine: String? {
        let told = news.flatMap(\.allRows).filter { $0.rows?.isEmpty != false && !$0.id.hasPrefix(KnownWord.piecePrefix) }
        guard let first = told.first else { return nil }
        let line = first.tone == .failed ? "Went wrong: " + first.title : first.title
        return told.count > 1 ? line + " and \(told.count - 1) more" : line
    }
}

public struct PresenceFace: Codable, Hashable, Sendable {
    public var line: String
    public var link: String?
    public init(line: String, link: String? = nil) { (self.line, self.link) = (line, link) }
}
