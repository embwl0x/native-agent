import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `MultimodalTTS.swift` | `MultimodalTTSError`, `SwiftOpenAITTSClient` |

public enum MultimodalTTSError: Error, Equatable, Sendable, LocalizedError {
    case trustDenied
    case notConfigured
    case authRejected
    case apiError(status: Int)
    case transport(message: String)
    case emptyText
    case tooLong
    case routeHasNoSpeech(route: String)

    public var errorDescription: String? {
        switch self {
        case .trustDenied:
            return "I don’t have permission to use the cloud voice."
        case .notConfigured:
            return "I need a separate key for the cloud voice. Ask me to use the Mac voice or add a key in Providers → OpenAI API."
        case .authRejected:
            return "OpenAI rejected the voice key. Ask me to use the Mac voice or check Providers → OpenAI API."
        case .apiError:
            return "OpenAI could not create read-aloud audio. Try again later."
        case .transport:
            return "OpenAI read-aloud could not finish. Check your connection and try again."
        case .emptyText:
            return "There is no text to read aloud."
        case .tooLong:
            return "This passage is longer than one read-aloud request takes."
        case .routeHasNoSpeech(let route):
            return "I can’t use the cloud voice with \(route). Ask me to use the Mac voice."
        }
    }
}

public final class SwiftOpenAITTSClient: Sendable {
    public static let ttsURL = URL(string: "https://api.openai.com/v1/audio/speech")!
    public let model: String
    public static let userAgent = "NativeAgent/0.2.0"
    public static let maxInputChars = 4096
    public static let timeoutSeconds: TimeInterval = 60

    private let dataRoot: URL

    public init(model: String, dataRoot: URL) {
        self.model = model
        self.dataRoot = dataRoot
    }

    private func ttsOpenAIAllowed() throws -> Bool {
        try TrustCenter(dataRoot: dataRoot).loadMultimodalPolicyChecked().tts_openai
    }

    public func synthesize(text: String, voice: String, format: String) async throws -> Data {
        guard try ttsOpenAIAllowed() else { throw MultimodalTTSError.trustDenied }

        if text.isEmpty { throw MultimodalTTSError.emptyText }
        guard text.unicodeScalars.count <= SwiftOpenAITTSClient.maxInputChars else { throw MultimodalTTSError.tooLong }

        guard let key = try LLMCredentialResolver.checkedAPIKey(
                providerConfigFile: "openai.json",
                dataRoot: dataRoot),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MultimodalTTSError.notConfigured
        }

        var req = URLRequest(url: SwiftOpenAITTSClient.ttsURL)
        req.httpMethod = "POST"
        req.timeoutInterval = SwiftOpenAITTSClient.timeoutSeconds
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(SwiftOpenAITTSClient.userAgent, forHTTPHeaderField: "User-Agent")

        let body: [String: Any] = [
            "model": model,
            "input": text,
            "voice": voice,
            "response_format": format,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            if error is CancellationError { throw CancellationError() }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                throw CancellationError()
            }
            throw MultimodalTTSError.transport(message: nsError.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw MultimodalTTSError.transport(message: "non-HTTP response")
        }
        if http.statusCode == 401 {
            throw MultimodalTTSError.authRejected
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MultimodalTTSError.apiError(status: http.statusCode)
        }
        return data
    }
}
