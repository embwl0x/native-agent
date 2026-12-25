import Foundation
import NaturalLanguage
import Synchronization
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MemoryRecallQueryExpansion.swift` | `MemoryRecallQueryExpansion`: persona/user name-aware first-person recall rewrites |

public enum MemoryRecallQueryExpansion {
    public struct Names: Sendable, Equatable {
        public var agent: String?
        public var user: String?
        public var isEmpty: Bool { agent == nil && user == nil }
    }

    public static func rewrite(_ text: String, names: Names) -> String? {
        rewrite(text, speaker: names.agent, addressee: names.user)
    }

    public static func rewriteIncoming(_ text: String, names: Names, turn: Turn) -> String? {
        if let author = turn.afterTurnOrigin?.attribution ?? turn.messageAttribution {
            let speaker = author.speakerName(dataRoot: turn.dataRoot, user: names.user, agent: names.agent)
            return rewrite(text, speaker: speaker, addressee: names.agent)
        }
        let origin = turn.origin
        let recordedAgent = origin?.agent
        let speaker = origin?.authored == .agent
            ? recordedAgent.flatMap { $0 == "self" ? names.agent : $0 }
            : names.user
        return rewrite(text, speaker: speaker, addressee: names.agent)
    }

    public static func rewrite(_ text: String, speaker: String?, addressee: String?) -> String? {
        guard speaker != nil || addressee != nil else { return nil }
        let matches = text.matches(of: /\b(?:I(?:'m)?|(?i:me|myself|my|mine|you|yourself|your|yours))\b/)
        guard !matches.isEmpty, NLLanguageRecognizer.dominantLanguage(for: text) == .english else { return nil }
        var out = "", start = text.startIndex
        for match in matches {
            out += text[start..<match.range.lowerBound]
            let word = String(match.output)
            switch word.lowercased() {
            case "my", "mine": out += speaker.map { $0 + "'s" } ?? word
            case "i'm": out += speaker.map { $0 + " is" } ?? word
            case "you", "yourself": out += addressee ?? word
            case "your", "yours": out += addressee.map { $0 + "'s" } ?? word
            default: out += speaker ?? word
            }
            start = match.range.upperBound
        }
        out += text[start...]
        return out == text ? nil : out
    }

    public static func names(storeDirectory: URL) throws -> Names {
        let url = storeDirectory.appendingPathComponent("profile.json")
        let modified: Date?
        do { modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { modified = nil }
        return try cache.withLock { cache in
            if let cached = cache[url.path], cached.modified == modified { return cached.names }
            let profile = try KnowledgeGraphIndexer.profileNames(profileURL: url)
            let names = Names(agent: profile.agent, user: profile.user)
            cache[url.path] = (modified, names)
            return names
        }
    }

    private static let cache = Mutex<[String: (modified: Date?, names: Names)]>([:])
}
