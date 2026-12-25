import MacNerves
import PersistenceCore
// Blueprint: | `AppActions+Kinds.swift` | The kinds the app's own actions answer with, by name |

extension AppActions {
    private static let partKinds: [any DoorThing.Type] = [MailMessage.self]

    private static let kept: Result<[String: AnswerForm], Error> = Result {
        var found: [String: AnswerForm] = [:]
        func collect(_ form: AnswerForm) {
            switch form {
            case .list(let row), .map(let row): collect(row)
            case .fields(let kind, let fields):
                if let kind { found[kind] = form }
                for field in fields { collect(field.form) }
            case .either(let forms): forms.forEach(collect)
            case .text, .integer, .number, .flag, .open: break
            }
        }
        for action in try seedActions { collect(action.answerForm) }
        for kind in partKinds { collect(try AnswerForm.of(kind)) }
        return found
    }

    static var kinds: [String: AnswerForm] { get throws { try kept.get() } }
}
