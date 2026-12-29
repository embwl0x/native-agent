import Foundation
// Blueprint: | `CountsFace.swift` | `CountsFace`: what waits on the user, the newest news on Today (`NewsFace`: its title and how many more, leaving out the answer in one chat when that is already said beside it; `words`: the one sign of what they don't know yet), what is still out, panel freshness and status values for the Mac face |

public struct CountsFace: FaceValue {
    public var waiting = WaitingFace()
    public var panels = PanelFreshnessFace()
    public var statuses = CountStatusValues()
    public var presence: PresenceFace?
    public var news: NewsFace?

    public init() {}

    public var words: String? { waiting.words ?? news?.line() }
}

public struct NewsFace: Codable, Hashable, Sendable {
    struct Row: Codable, Hashable, Sendable {
        let title: String
        let answers: String?
    }

    let rows: [Row]

    public func line(besideAnswerIn chat: String? = nil) -> String? {
        let told = chat == nil ? rows : rows.filter { $0.answers != chat }
        guard let first = told.first else { return nil }
        return told.count > 1 ? first.title + " and \(told.count - 1) more" : first.title
    }
}

public extension PartFace {
    var news: [Section] { sections.filter { $0.id == "asked" || $0.id == "changed" } }

    var newsFace: NewsFace? {
        let rows = news.flatMap { section in
            section.allRows.filter { $0.rows?.isEmpty != false && !$0.id.hasPrefix(KnownWord.piecePrefix) }.map { row in
                NewsFace.Row(title: row.tone == .failed ? "Went wrong: " + row.title : row.title,
                             answers: section.id == "asked" ? row.open.flatMap(FaceLink.init)?.session : nil)
            }
        }
        return rows.isEmpty ? nil : NewsFace(rows: rows)
    }
}

public struct PresenceFace: Codable, Hashable, Sendable {
    public var line: String
    public var link: String?
    public init(line: String, link: String? = nil) { (self.line, self.link) = (line, link) }
}
