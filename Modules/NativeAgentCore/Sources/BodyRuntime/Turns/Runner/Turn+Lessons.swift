import NativeAgentCore
// Blueprint: | `Turn+Lessons.swift` | The lessons about its acts that reached the agent in this turn; each act made after them says they stood beside it |

private enum TurnLessonsPart: TurnPart { static let unset: Set<String> = [] }

extension Turn {
    var lessons: Set<String> {
        get { self[TurnLessonsPart.self] }
        set { self[TurnLessonsPart.self] = newValue }
    }
}
