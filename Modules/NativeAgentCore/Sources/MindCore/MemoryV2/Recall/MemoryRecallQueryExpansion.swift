import Foundation
import Synchronization
import NativeAgentCore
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
        let origin = turn.origin
        let recordedAgent = origin?.agent
        let speaker = origin?.authored == .agent
            ? recordedAgent.flatMap { $0 == "self" ? names.agent : $0 }
            : names.user
        return rewrite(text, speaker: speaker, addressee: names.agent)
    }

    public static func rewrite(_ text: String, speaker: String?, addressee: String?) -> String? {
        guard speaker != nil || addressee != nil else { return nil }
        var out = text
        func swap(_ pattern: String, _ replacement: String, caseInsensitive: Bool = true) {
            let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(
                in: out, range: range,
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
            )
        }
        if let agent = speaker {
            swap("\\b(?:me|myself)\\b", agent)
            swap("\\b(?:my|mine)\\b", agent + "'s")
            swap("\\bI'm\\b", agent + " is", caseInsensitive: false)
            swap("\\bI\\b", agent, caseInsensitive: false)
        }
        if let user = addressee {
            swap("\\b(?:you|yourself)\\b", user)
            swap("\\b(?:your|yours)\\b", user + "'s")
        }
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
