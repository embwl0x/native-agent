import Foundation
// Blueprint: | `Turn+CardShown.swift` | What the agent's card showed beside the user's words as they sent them: set by the door the words came through, held by that turn alone and told to the agent in one line as the body's own reading |

private struct CardShown: Sendable {
    let turn: String
    let words: String
}

private enum CardShownPart: TurnPart { static let unset: CardShown? = nil }

extension Turn {
    public var cardShown: String? {
        get { self[CardShownPart.self].flatMap { $0.turn == id ? $0.words : nil } }
        set { self[CardShownPart.self] = newValue.map { CardShown(turn: id, words: $0) } }
    }

    public var cardShownLine: String? {
        cardShown.map {
            "As the user wrote this, my card beside their words showed: \"\($0)\". That is my body's own reading of a name in their words, not something they chose, pressed or said."
        }
    }

    public var saidBeside: [String] { [answerHeardLine, cardShownLine].compactMap(\.self) }
}
