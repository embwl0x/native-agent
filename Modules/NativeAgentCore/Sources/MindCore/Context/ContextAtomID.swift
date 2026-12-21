import CryptoKit
import Foundation
// Blueprint: | `ContextAtomID.swift` | Canonical context atom identifier and stable source, atom and delivery digests |

public struct ContextAtomID: RawRepresentable, Codable, Hashable, Sendable, Comparable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum ContextStableID {
    public static func source(owner: String, locator: String) -> ContextSourceID {
        ContextSourceID(rawValue: "source:" + digest(parts: [owner, locator]))
    }

    public static func atom(
        sourceID: ContextSourceID,
        kind: ContextAtomKind,
        headingPath: [String],
        blockAnchor: String
    ) -> ContextAtomID {
        ContextAtomID(rawValue: "atom:" + digest(parts: [
            sourceID.rawValue,
            kind.rawValue,
            headingPath.joined(separator: "/"),
            blockAnchor,
        ]))
    }

    package static func delivery(sessionID: String, userMessageID: String) -> String {
        digest(parts: ["context-delivery-v1", sessionID, userMessageID])
    }

    package static func delivery(text: String) -> String {
        digest(parts: [text])
    }

    public static func digest(parts: [String]) -> String {
        var hasher = SHA256()
        for part in parts {
            let bytes = Data(part.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { unsafe hasher.update(bufferPointer: $0) }
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
