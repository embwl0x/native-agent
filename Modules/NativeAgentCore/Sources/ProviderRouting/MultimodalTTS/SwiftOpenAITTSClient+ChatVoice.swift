import Foundation
// Blueprint: | `SwiftOpenAITTSClient+ChatVoice.swift` | Cloud speech synthesis bound to Chat's provider |

extension SwiftOpenAITTSClient {
    public static func synthesizeChat(text: String, dataRoot: URL, voice: @Sendable () -> String) async throws -> Data {
        let router = ProviderRouter(dataRoot: dataRoot)
        let account = try await router.chatRouteProvider()
        guard let account, let model = FirstPartyModelCatalog.speechModel(forProviderID: account) else {
            throw MultimodalTTSError.routeHasNoSpeech(route: account.map { ProviderRouter.displayName(for: $0) } ?? "this Chat setup")
        }
        return try await SwiftOpenAITTSClient(model: model, dataRoot: dataRoot)
            .synthesize(text: text, voice: voice(), format: "mp3")
    }
}
