import Foundation
// Blueprint: | `PaletteFace.swift` | Everything an open palette can jump to, held whole while it is open, and the passages one query finds inside conversations and memories |

public struct PaletteCandidate: Codable, Sendable, Equatable, Identifiable {
    public var row: PartFace.Row
    public var target: FacePaletteTarget
    public var words: String?
    public var shownFirst: Bool
    public var id: String { row.id }

    public init(row: PartFace.Row, target: FacePaletteTarget, words: String? = nil, shownFirst: Bool = false) {
        self.row = row
        self.target = target
        self.words = words
        self.shownFirst = shownFirst
    }
}

public struct PaletteFace: FaceValue {
    public var view: UUID
    public var candidates: [PaletteCandidate]
    public var sourceFailures: [String: WireFailure]
    public var state: FaceReadState
    public init(view: UUID, candidates: [PaletteCandidate], sourceFailures: [String: WireFailure], state: FaceReadState) {
        self.view = view
        self.candidates = candidates
        self.sourceFailures = sourceFailures
        self.state = state
    }
}

public struct PalettePassagesFace: FaceValue {
    public var view: UUID
    public var query: String
    public var candidates: [PaletteCandidate]
    public var sourceFailures: [String: WireFailure]
    public var additionalMessages: Int?
    public init(view: UUID, query: String, candidates: [PaletteCandidate], sourceFailures: [String: WireFailure], additionalMessages: Int?) {
        self.additionalMessages = additionalMessages
        self.view = view
        self.query = query
        self.candidates = candidates
        self.sourceFailures = sourceFailures
    }
}
