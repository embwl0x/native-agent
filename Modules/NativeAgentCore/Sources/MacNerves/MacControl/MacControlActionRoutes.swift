import NativeAgentCore
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacControlActionRoutes.swift` | Canonical MacControlResult dispatch receipts and bridge action paths |

public enum MacControlActionRoutes {
    @concurrent public static func run(path: String, bodyData: Data, dataRoot: URL, turn: Turn, context: MacOperationContext,
                                      makeClient: @Sendable (URL) -> any MacControlClient) async throws -> JSONValue {
        let bodyDict: [String: JSONValue]? = {
            if bodyData.isEmpty { return [:] }
            guard let parsed = try? JSONValue.parse(bodyData),
                  case .object(let object) = parsed else { return nil }
            return object
        }()
        if let bodyDict, let action = Self.macControlActionFromPath(path) {
            guard macControlDispatchableActions.contains(action) else {
                return .object(["error": .string("unknown_action"), "action": .string(action)])
            }
            let impl = makeClient(dataRoot)
            do {
                return try await impl.dispatch(action: action, body: bodyDict, turn: turn, context: context).toJSON(readContent: context.readContent)
            } catch let mcErr as MacControlError {
                return .object([
                    "error": .string(mcErr.errorDescription ?? "\(mcErr)"),
                    "dispatched_via": .string("swift"),
                ])
            }
        }
        return .object([
            "error": .string("MacControl Swift dispatch did not serve \(path)"),
            "dispatched_via": .string("swift"),
        ])
    }

    fileprivate static func macControlActionFromPath(_ path: String) -> String? {
        let prefix = PhoneMacControlAction.pathPrefix
        guard path.hasPrefix(prefix) else { return nil }
        let action = String(path.dropFirst(prefix.count))
        return action.isEmpty ? nil : action
    }
}
