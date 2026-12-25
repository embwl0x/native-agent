import Foundation
import NativeAgentShared
// Blueprint: | `CognitiveCareMove.swift` | One movement the agent makes in a care of its own, and why one was not made |

public struct CognitiveCareMove: Sendable, Equatable {
    public typealias Outcome = (care: CognitiveCare, changed: Bool, selfFailure: String?)

    struct SelfFailure: Error {
        let id: UUID
        let detail: String
    }

    public var care: String?
    public var attended: UUID?
    public var question: String?
    public var outside: String?
    public var folds = false
    public var answered: String?
    public var which: String?
    public var stance: String?
    public var because: String?
    public var rests = false
    public var letsGo = false
    public var source: String

    public init(source: String) {
        self.source = source
    }

    var identity: UUID {
        StableHash.sha256UUID(utf8: ["care.move", source, care ?? "", attended?.uuidString ?? "", question ?? "", outside ?? "", answered ?? "",
            which ?? "", stance ?? "", because ?? "", "\(folds) \(rests) \(letsGo)"].joined(separator: "\u{1F}"))
    }

    package var changesQuestionOrStance: Bool { question != nil || answered != nil || stance != nil || rests }

    var felt: String {
        answered != nil ? "answered" : rests ? "let it rest" : stance != nil ? "came to stand" : "wondering"
    }

    var note: String {
        String((answered ?? stance ?? question ?? "let the question rest").prefix(CognitiveCare.noteCharacters))
    }
}

public enum CognitiveCareMoveRefusal: Error, Sendable, Equatable, CustomStringConvertible {
    case noCare(String)
    case root(String)
    case whichQuestion([String])
    case sameQuestion(String)

    public var reason: String {
        switch self {
        case .noCare: "no_such_care"
        case .root: "root_care"
        case .whichQuestion: "which_question"
        case .sameQuestion: "same_question"
        }
    }

    public var description: String {
        switch self {
        case .noCare(let words): "I found no care called \"\(words)\". Use its full title"
        case .root(let about): "I can’t let go of a root like \(about) this way"
        case .whichQuestion(let open) where open.isEmpty: "I have no open question on that care"
        case .whichQuestion(let open): "I need \"which\" to name an open question by number or words. Open: " + open.joined(separator: " | ")
        case .sameQuestion(let told): "That closes the question it asks next: \(told). Leave out \"outside\" and \"folds\", or ask a different next question"
        }
    }
}
