import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftNativeLLMClient+Assembly.swift` | Resident provider assembly and explicit alternate-root refusal |

public func makeResidentProviderLLMClient(
    dataRoot: URL = PersistenceCore.defaultDataRoot(),
    providersRoot: URL? = nil,
    router suppliedRouter: SwiftNativeProviderRouting? = nil,
    lifecycleObserver: (any LLMCallLifecycleObserving)? = nil
) -> any LLMClient {
    let credentialRoot = providersRoot?.standardizedFileURL
    let router = suppliedRouter ?? SwiftNativeProviderRouting(dataRoot: credentialRoot ?? dataRoot)
    let usesCanonicalBody = credentialRoot != nil
        || dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL
    let llm: any LLMClient
    if usesCanonicalBody {
        let telemetryRoot: URL? = credentialRoot == nil ? nil : dataRoot
        let registry = ProviderRegistry(dataRoot: dataRoot, credentials: credentialRoot, telemetry: telemetryRoot)
        llm = SwiftNativeLLMClient(
            router: router, registry: registry,
            diagnosticDataRoot: dataRoot,
            lifecycleObserver: lifecycleObserver,
            moonshotCatalogDataRoot: credentialRoot ?? PersistenceCore.defaultDataRoot()
        )
    } else {
        // An unnamed alternate credential root cannot borrow the live body.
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
