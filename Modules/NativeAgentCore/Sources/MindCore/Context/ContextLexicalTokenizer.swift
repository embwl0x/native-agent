import Foundation
import NativeAgentCore
// Blueprint: | `ContextLexicalTokenizer.swift` | Shared lexical normalization and tokenization |

enum ContextLexicalTokenizer {
    private static let routingStopWords: Set<String> = RecallLexicalNormalization.stopWords

    static func tokens(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.compactMap {
            let token = String($0)
            return routingStopWords.contains(token) ? nil : RecallLexicalNormalization.term(token)
        })
    }
}
