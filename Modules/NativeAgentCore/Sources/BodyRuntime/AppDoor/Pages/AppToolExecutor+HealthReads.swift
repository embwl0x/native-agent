import PersistenceCore
import NativeAgentCore
// Blueprint: | `AppToolExecutor+HealthReads.swift` | Doctor and Telegram results |

extension AppToolExecutor {
    func healthRead(_ item: String, turn: Turn) async throws -> JSONValue {
        item == "doctor" ? try await doctorStatusProvider(nil, nil, turn) : try await telegramStatusProvider()
    }

    static func healthResult(_ result: JSONValue, surface: String) -> JSONValue {
        guard case .object(var object) = result else { return result }
        object["runtime"] = .string("swift-native")
        object["surface"] = .string(surface)
        return .object(object)
    }
}
