import MindCore
import PersistenceCore
// Blueprint: | `InnerStateProviding.swift` | Injected read port for inner-state evidence |

public protocol InnerStateProviding: Sendable {
    func innerStateReading(
        windowHours: Double,
        detail: CognitiveInnerStateReading.Detail,
        request: CognitiveCapsuleRequest,
        audience: CognitiveInnerStateReading.Audience
    ) async -> CognitiveInnerStateReading
    func nextNight() async throws -> JSONValue
}
