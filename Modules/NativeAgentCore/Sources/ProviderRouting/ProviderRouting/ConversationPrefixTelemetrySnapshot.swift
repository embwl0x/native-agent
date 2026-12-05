import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPrefixTelemetrySnapshot.swift` | Bounded conversation-prefix receipt with digests and redacted previews |

public struct ConversationPrefixTelemetrySnapshot: Sendable, Equatable {
    public let shapeVersion: String
    public let prefixFingerprintSHA256: String
    public let historyMessageCount: Int
    public let historyMessageChars: Int
    public let volatileBlockChars: Int
    public let volatileDelivery: String
    public let historyContextWindow: String
    public let messageCount: Int
    public let messageDigests: [String]
    /// One digest per cacheable-prefix message, excluding the current user message. Reuse requires turn N's list to prefix turn N+1's; the whole-prefix
    /// hash changes each turn.
    public let prefixMessageDigests: [String]
    /// Bounded prefix conversation excerpts, credential-redacted before truncation.
    public let headPreviews: [String]
    public let stablePrefixFingerprintSHA256: String
    public let toolsFingerprintSHA256: String
    public let historyHeadFingerprintSHA256: String
    public init(
        shapeVersion: String,
        prefixFingerprintSHA256: String,
        historyMessageCount: Int,
        historyMessageChars: Int,
        volatileBlockChars: Int,
        volatileDelivery: String,
        historyContextWindow: String,
        messageCount: Int = 0,
        messageDigests: [String] = [],
        prefixMessageDigests: [String] = [],
        stablePrefixFingerprintSHA256: String = "",
        toolsFingerprintSHA256: String = "",
        historyHeadFingerprintSHA256: String = "",
        headPreviews: [String] = []
    ) {
        self.shapeVersion = shapeVersion
        self.prefixFingerprintSHA256 = prefixFingerprintSHA256
        self.historyMessageCount = historyMessageCount
        self.historyMessageChars = historyMessageChars
        self.volatileBlockChars = volatileBlockChars
        self.volatileDelivery = volatileDelivery
        self.historyContextWindow = historyContextWindow
        self.messageCount = messageCount
        self.messageDigests = messageDigests
        self.prefixMessageDigests = prefixMessageDigests
        self.headPreviews = headPreviews
        self.stablePrefixFingerprintSHA256 = stablePrefixFingerprintSHA256
        self.toolsFingerprintSHA256 = toolsFingerprintSHA256
        self.historyHeadFingerprintSHA256 = historyHeadFingerprintSHA256
    }

    public var payload: [String: JSONValue] {
        var out: [String: JSONValue] = [
            "shapeVersion": .string(shapeVersion),
            "prefixFingerprintSHA256": .string(prefixFingerprintSHA256),
            "historyMessageCount": .int(Int64(historyMessageCount)),
            "historyMessageChars": .int(Int64(historyMessageChars)),
            "volatileBlockChars": .int(Int64(volatileBlockChars)),
            "volatileDelivery": .string(volatileDelivery),
            "historyContextWindow": .string(historyContextWindow),
            "messageCount": .int(Int64(messageCount)),
            "messageDigests": .array(messageDigests.map { .string($0) }),
            "prefixMessageDigests": .array(prefixMessageDigests.map { .string($0) }),
            "headPreviews": .array(headPreviews.map { .string($0) }),
        ]
        if !stablePrefixFingerprintSHA256.isEmpty {
            out["component.stablePrefixSHA256"] = .string(stablePrefixFingerprintSHA256)
        }
        if !toolsFingerprintSHA256.isEmpty {
            out["component.toolsSHA256"] = .string(toolsFingerprintSHA256)
        }
        if !historyHeadFingerprintSHA256.isEmpty {
            out["component.historyHeadSHA256"] = .string(historyHeadFingerprintSHA256)
        }
        return out
    }
}
