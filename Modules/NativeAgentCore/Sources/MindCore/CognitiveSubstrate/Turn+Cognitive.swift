import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `Turn+Cognitive.swift` | `Turn` parts cognition owns: the incoming row's after-turn origin, claimed care wakes, stable question numbers and what a thought attends |

private enum AfterTurnOriginPart: TurnPart { static let unset: AfterTurnOrigin? = nil }
private enum CareWakesPart: TurnPart { static let unset: [CognitiveCareWake] = [] }
private enum AttendedPart: TurnPart { static let unset: JSONValue? = nil }

package final class CareNumbers: TurnPart, Sendable {
    package static let unset: CareNumbers? = nil
    private let held: Mutex<[UUID: [UUID]]>

    package init(_ saved: [UUID: [UUID]]? = nil) {
        held = Mutex(saved ?? [:])
    }

    package var shown: [UUID: [UUID]]? { held.withLock { $0.isEmpty ? nil : $0 } }

    @discardableResult
    package func show(_ care: UUID, _ questions: [CognitiveCare.Question]) -> [Int] {
        guard !questions.isEmpty else { return [] }
        return held.withLock { shown in
            var ids = shown[care] ?? []
            var numbers = Dictionary(ids.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
            for question in questions where numbers[question.id] == nil {
                ids.append(question.id)
                numbers[question.id] = ids.count
            }
            shown[care] = ids
            return questions.compactMap { numbers[$0.id] }
        }
    }
}

extension Turn {
    public var afterTurnOrigin: AfterTurnOrigin? {
        get { self[AfterTurnOriginPart.self] }
        set { self[AfterTurnOriginPart.self] = newValue }
    }
    public var careWakes: [CognitiveCareWake] {
        get { self[CareWakesPart.self] }
        set { self[CareWakesPart.self] = newValue }
    }
    public var attended: JSONValue? {
        get { self[AttendedPart.self] }
        set { self[AttendedPart.self] = newValue }
    }
}
