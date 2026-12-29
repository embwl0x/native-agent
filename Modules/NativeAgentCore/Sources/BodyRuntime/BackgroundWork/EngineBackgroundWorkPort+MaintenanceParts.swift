import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `EngineBackgroundWorkPort+MaintenanceParts.swift` | Effect-free authored maintenance words, and whether the next copy is due |

extension EngineBackgroundWorkPort {
    func assistanceCard(dataRoot: URL, input: JSONValue) async throws -> AssistanceCardContent {
        try await maintenancePart(dataRoot: dataRoot, id: "native-diagnostics", input: input,
            origin: "maintenance:assistance-card", as: AssistanceCardContent.self)
    }

    func copyIsDue(dataRoot: URL, input: JSONValue) async throws -> Bool {
        try await maintenancePart(dataRoot: dataRoot, id: "backup-cadence", input: input,
            origin: "maintenance:backup-cadence", as: Bool.self)
    }

    private func maintenancePart<Value: Codable & Sendable>(dataRoot: URL, id: String, input: JSONValue,
        origin: String, as type: Value.Type) async throws -> Value {
        try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(envelope: .native(origin)) { door in
            switch await Parts(root: dataRoot).call(id: id, input: input, invocation: door.invocation, as: type) {
            case .success(let content): return content
            case .failure(let error) where error.code == "cancelled": throw CancellationError()
            case .failure(let error): throw error
            }
        }
    }
}
