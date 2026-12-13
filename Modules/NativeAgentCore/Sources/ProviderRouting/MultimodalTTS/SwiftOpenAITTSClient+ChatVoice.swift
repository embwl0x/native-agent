import Foundation
// Blueprint: | `SwiftOpenAITTSClient+ChatVoice.swift` | Cloud speech synthesis bound to Chat's provider |

extension SwiftOpenAITTSClient {
    public static func synthesizeChat(text: String, dataRoot: URL, voice: @Sendable () -> String) async throws -> (audio: Data, unread: Int) {
        let router = ProviderRouter(dataRoot: dataRoot)
        guard let chatProvider = try await router.chatRouteProvider(),
              let model = FirstPartyModelCatalog.speechModel(forProviderID: chatProvider) else {
            throw MultimodalTTSError.routeHasNoSpeech(route: "Chat's provider")
        }
        return try await SwiftOpenAITTSClient(model: model, dataRoot: dataRoot)
            .synthesize(text: text, voice: voice(), format: "mp3")
    }
}
