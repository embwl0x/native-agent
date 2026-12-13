import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ProviderRoutingError.swift` | Provider routing and configuration failures |

public enum ProviderRoutingError: Error, LocalizedError {
    case invalidRequest
    case providerNotFound
    case configurationFailed(String)
    case invalidResponse(status: Int)
    case unavailable
    case underlying(String)

    public var errorDescription: String? {
        repair.message
    }

    var repair: ToolFailureError {
        let code: String
        let detail: String
        let effects: ToolFailureError.Effects
        let instruction: String
        switch self {
        case .invalidRequest:
            (code, detail, effects) = ("provider_request_invalid", "The provider request has missing or unsupported input.", .none)
            instruction = "Read Providers and correct the request's required fields and supported values."
        case .providerNotFound:
            (code, detail, effects) = ("provider_not_found", "The requested account is not in Providers.", .none)
            instruction = "Read Providers and select an account listed there."
        case .configurationFailed(let message):
            (code, detail, effects) = ("provider_configuration_failed", "Provider configuration failed: \(message)", .unknown)
            instruction = "Read Providers and correct the reported configuration before saving."
        case .invalidResponse(let status):
            (code, detail, effects) = ("provider_http_rejected", "The provider endpoint answered HTTP \(status).", .none)
            instruction = "Read Providers to inspect this account's connection and model access."
        case .unavailable:
            (code, detail, effects) = ("provider_route_unavailable", "No connected account offers a model for this request.", .none)
            instruction = "Read Providers; connect an account and select a model it offers."
        case .underlying(let message):
            (code, detail, effects) = ("provider_state_unavailable", "Provider state is unavailable: \(message)", .unknown)
            instruction = "Inspect providers.routing_repair and correct the reported saved state before changing the selection."
        }
        let input: [String: JSONValue]
        let control: String
        if case .underlying = self {
            input = ["action": .string("setting.get"), "args": .object(["setting": .string("providers.routing_repair")])]
            control = "app {action:\"setting.get\",args:{setting:\"providers.routing_repair\"}}"
        } else {
            input = ["page": .string("providers")]
            control = "app {page:\"providers\"}"
        }
        return ToolFailureError("\(code): \(detail) \(instruction) Use \(control).", effects: effects, owner: "provider routing",
            nextCall: ToolFailureError.call("app", input),
            code: code, instruction: instruction, recovery: .inspect)
    }
}
