import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoorAdmissionError.swift` | Argument admission failure evidence |

enum DoorAdmissionError: Error {
    case badArguments(JSONValue.SchemaProblem)
    case schemaUnavailable(ToolFailureError)

    var failure: ToolFailureError {
        switch self {
        case .badArguments(let problem):
            ToolFailureError("\(problem.words). Nothing ran.", argumentPath: problem.path, accepted: problem.expected,
                effects: .none, code: "invalid_arguments")
        case .schemaUnavailable(let failure): failure
        }
    }
}
