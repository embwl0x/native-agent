import Foundation
// Blueprint: | `Turn+AnswerHeard.swift` | Whether the user takes this turn's answer by ear: set by the door that will speak it, held by that turn alone and told to the agent in one line |

private enum AnswerHeardPart: TurnPart { static let unset: String? = nil }

extension Turn {
    public static let answerHeardKey = "answerHeard"

    public var answerIsHeard: Bool {
        get { self[AnswerHeardPart.self] == id }
        set { self[AnswerHeardPart.self] = newValue ? id : nil }
    }

    public var answerHeardLine: String? {
        guard answerIsHeard else { return nil }
        return "The user takes my answer by ear. I lead with it, or with the one thing worth correcting before I work, in one short sentence; with neither, I start without a word. What is long waits written here, and I say so."
    }
}
