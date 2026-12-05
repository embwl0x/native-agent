import Foundation
import NativeAgentCore

#if canImport(FoundationModels)
import FoundationModels
#endif
// Blueprint: | `OnDeviceClassification.swift` | `OnDeviceClassification`: exact category prompt and reply parsing |


public enum FoundationModelsError: Error, Sendable, Equatable {
    case unavailable
    case decodeFailed(String)
    case generationFailed(String)
    case classificationNoMatch(String)
}

public enum OnDeviceClassification {

    /// True only on macOS 26+ with Apple Intelligence enabled and the `FoundationModels` framework present at compile time.
    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
        return SystemLanguageModel.default.isAvailable
        #else
        return false
        #endif
    }

    public static func classify(content: String, into categories: [String]) async throws -> String {
        guard !categories.isEmpty else {
            throw FoundationModelsError.generationFailed("empty categories")
        }
        #if canImport(FoundationModels)
        if SystemLanguageModel.default.isAvailable {
            let prompt = try classifyPrompt(content: content, categories: categories)
            do {
                let session = LanguageModelSession()
                let response = try await session.respond(to: prompt)
                return try matchCategory(reply: response.content, categories: categories)
            } catch let error as FoundationModelsError {
                throw error
            } catch {
                throw FoundationModelsError.generationFailed(String(describing: error))
            }
        }
        throw FoundationModelsError.unavailable
        #else
        throw FoundationModelsError.unavailable
        #endif
    }

    public static func matchCategory(reply: String, categories: [String]) throws -> String {
        guard categories.contains(reply) else {
            throw FoundationModelsError.classificationNoMatch(reply)
        }
        return reply
    }


    public static func classifyPrompt(content: String, categories: [String]) throws -> String {
        try completionPolicy("kind-classification", section: "prompt", arguments: [
            categories.joined(separator: ", "),
            content
        ])
    }

}
