// Blueprint: | `ViewLine.swift` | The line a view rests as: the result and its tone, whether that tone is news, and a failed or stale reading kept distinct from calm |

public struct ViewLine: Codable, Hashable, Sendable {
    public static let limit = 80

    public var words: String
    public var tone: PartFace.Tone
    public var news: Bool
    public var unavailable: Bool?

    public init(words: String, tone: PartFace.Tone, news: Bool) {
        self.words = words
        self.tone = tone
        self.news = news
    }

    public init(unavailable words: String) {
        self.init(words: words, tone: .quiet, news: false)
        unavailable = true
    }

    public var calm: Bool { unavailable != true && !news && tone != .attention && tone != .failed && tone != .done }
}
