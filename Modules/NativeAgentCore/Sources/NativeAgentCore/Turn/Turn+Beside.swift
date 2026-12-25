import Foundation
// Blueprint: | `Turn+Beside.swift` | What a door knows about this turn's message beside its words (what speech recognition was unsure of, when and where its pictures were taken): held by that turn alone and laid under its words once |

private struct BesideWords: Sendable {
    let turn: String
    let words: String
}

private enum BesidePart: TurnPart { static let unset: BesideWords? = nil }

extension Turn {
    public static let unsureKey = "unsureWords"

    public var beside: String? {
        get { self[BesidePart.self].flatMap { $0.turn == id ? $0.words : nil } }
        set { self[BesidePart.self] = newValue.map { BesideWords(turn: id, words: $0) } }
    }
}
