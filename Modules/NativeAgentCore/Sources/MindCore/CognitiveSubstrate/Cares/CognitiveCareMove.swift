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
    public var again = false
    package var look: CognitiveCare.Look?
    public var unless: String?
    public var folds = false
    public var answered: String?
    public var which: String?
    package var shown: [UUID: [UUID]] = [:]
    public var stance: String?
    public var because: String?
    public var rests = false
    public var letsGo = false
    public var source: String

    public init(source: String) {
        self.source = source
    }

    package var identity: UUID {
        var fields: [String] = ["care.move", source, care ?? "", attended?.uuidString ?? "", question ?? "", outside ?? "", answered ?? "",
            which ?? "", stance ?? "", because ?? "", "\(folds) \(rests) \(letsGo)"]
        if again { fields.append("again") }
        if let unless { fields.append("unless:" + unless) }
        return StableHash.sha256UUID(utf8: fields.joined(separator: "\u{1F}"))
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
    case whichQuestion(CognitiveCare)
    case sameQuestion(String)
    case needsQuestion

    public var reason: String {
        switch self {
        case .noCare: "no_such_care"
        case .root: "root_care"
        case .whichQuestion: "which_question"
        case .needsQuestion: "no_question_for_again"
        case .sameQuestion: "same_question"
        }
    }

    public var description: String { description(numberedBy: nil) }

    package func description(numberedBy numbers: CareNumbers?) -> String {
        switch self {
        case .noCare(let words): "I found no care called \"\(words)\". Use its full title"
        case .root(let about): "I can’t let go of a root like \(about) this way"
        case .whichQuestion(let care) where care.questions.isEmpty: "I have no open question on \"\(care.about)\". Give care the title of the one you mean"
        case .whichQuestion(let care):
            "Use the number shown in this turn or the question’s words. Open on \"\(care.about)\": "
                + CognitiveCare.told(care.questions, on: care.id, numberedBy: numbers).joined(separator: " | ")
        case .needsQuestion: "For another try I need a question to keep on a care of my own"
        case .sameQuestion(let told): "That closes the question it asks next: \(told). Leave out \"outside\" and \"folds\", or ask a different next question"
        }
    }
}
