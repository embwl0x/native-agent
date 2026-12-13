import Foundation
import NativeAgentCore
import ProviderRouting
import PersistenceCore
// Blueprint: | `ContextWindowPolicy.swift` | Context-window readout from the powering model's verified default and the input room it gives. |

public enum ContextWindowPolicy {
    public static func readout(forModel model: String, providerID: String?, dataRoot: URL, call: LLMCall) async throws -> [String: JSONValue] {
        guard let window = ProviderRouting.verifiedContextLength(forModel: model, providerID: providerID, dataRoot: dataRoot), window > 0 else {
            throw ProviderRoutingError.configurationFailed("The selected model's context window is unavailable. Refresh its catalog in Providers.")
        }
        let output = try await SessionContextMeasurement.outputAllowance(model: model, providerID: providerID, dataRoot: dataRoot, call: call)
        let room = ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: output)
        return [
            "model": .string(model), "effective_tokens": .int(Int64(room)), "native_window_tokens": .int(Int64(window)),
            "native_window_source": .string("ProviderRouting verified model catalog for the selected provider/model"),
            "request_output_allowance_tokens": .int(Int64(output)),
            "meaning": .string("""
                The input room (effective_tokens) is the window less the response allowance, at most \(ContextBudgetPolicy.inputCeilingTokens) \
                tokens; the verbatim tail fills it, and at its bound the oldest whole turns drop to about half of it.
                """),
            "summary": .string("""
                Context window for \(model): \(window) tokens (model default), with \(output) tokens reserved for its response; \
                \(room) tokens of input room.
                """)
        ]
    }
}
