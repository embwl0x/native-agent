import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ProviderLLMClient+Assembly.swift` | Resident provider assembly and explicit alternate-root refusal |

public func makeResidentProviderLLMClient(
    dataRoot: URL = PersistenceCore.defaultDataRoot(),
    providersRoot: URL? = nil,
    router suppliedRouter: ProviderRouter? = nil,
    lifecycleObserver: (any LLMCallLifecycleObserving)? = nil,
    modelCallObserver: TurnPresentationModelCall.Observer? = nil
) -> any LLMClient {
    let credentialRoot = providersRoot?.standardizedFileURL
    let router = suppliedRouter ?? ProviderRouter(dataRoot: credentialRoot ?? dataRoot)
    let usesCanonicalBody = credentialRoot != nil
        || dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL
    let llm: any LLMClient
    if usesCanonicalBody {
        let telemetryRoot: URL? = credentialRoot == nil ? nil : dataRoot
        let registry = ProviderRegistry(dataRoot: dataRoot, credentials: credentialRoot, telemetry: telemetryRoot)
        llm = ProviderLLMClient(
            router: router, registry: registry,
            diagnosticDataRoot: dataRoot,
            lifecycleObserver: lifecycleObserver,
            moonshotCatalogDataRoot: credentialRoot ?? PersistenceCore.defaultDataRoot(),
            modelCallObserver: modelCallObserver
        )
    } else {
        llm = AlternateRootUnavailableChatLLMClient()
    }
    return llm
}

private struct AlternateRootUnavailableChatLLMClient: LLMClient {
    private func unavailable() -> NSError {
        NSError(
            domain: "ChatOrchestration",
            code: 503,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "default provider adapters are unavailable for an alternate data root",
            ]
        )
    }

    func complete(prompt: String, system: String?, model: String?, tools: [LLMToolSchema]?, call: LLMCall) async throws -> String {
        throw unavailable()
    }

    func servingProviderID(model: String?, call: LLMCall) async throws -> String {
        throw unavailable()
    }
}
