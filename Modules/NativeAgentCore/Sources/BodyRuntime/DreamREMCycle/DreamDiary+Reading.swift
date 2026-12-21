// Blueprint: | `DreamDiary+Reading.swift` | `DreamDiary.Reading`: a bounded reading of the held dreams with the dream switch |

extension DreamDiary {
    public struct Reading: Equatable, Sendable {
        public var entries: [DreamEntry] = []
        public var enabled = false
        public var totalEntries: Int?
        public init(entries: [DreamEntry] = [], enabled: Bool = false, totalEntries: Int? = nil) {
            self.entries = entries
            self.enabled = enabled
            self.totalEntries = totalEntries
        }
    }
}
