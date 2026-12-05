import Foundation
import NativeAgentShared
// Blueprint: | `SwiftOpenAITTSClient+ChatVoice.swift` | Cloud speech synthesis bound to Chat's provider |

extension SwiftOpenAITTSClient {
    public static func synthesizeChat(text: String, dataRoot: URL, voice: @Sendable () -> String) async throws -> (audio: Data, unread: Int) {
        let router = SwiftNativeProviderRouting(dataRoot: dataRoot)
        let snapshot = try await router.checkedRoutingSnapshot()
        // Chat's chosen route only, never one inferred from its model.
        guard let chatProvider = ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, "chat"),
              let model = FirstPartyModelCatalog.speechModel(forProviderID: chatProvider) else {
            throw MultimodalTTSError.routeHasNoSpeech(route: "Chat's provider")
        }
        return try await SwiftOpenAITTSClient(model: model, dataRoot: dataRoot)
            .synthesize(text: text, voice: voice(), format: "mp3")
    }
}
