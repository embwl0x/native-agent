import Foundation
import PersistenceCore
// Blueprint: | `ResearchFetchRecord.swift` | Retained web read, extraction and coverage receipt |

public struct ResearchFetchRecord: Sendable, Equatable {
    public let id: String
    public let url: String
    public let title: String?
    public let text: String
    public let createdAt: String
    public let coverage: JSONValue?
    public let sourceReceipt: JSONValue?
    public let verdict: [String: JSONValue]
    let retentionDirectory: URL

    public init(id: String, url: String, text: String, createdAt: String, verdict: [String: JSONValue], retentionDirectory: URL,
        coverage: JSONValue? = nil, sourceReceipt: JSONValue? = nil, title: String? = nil) {
        self.id = id
        self.url = url
        self.text = text
        self.createdAt = createdAt
        self.coverage = coverage
        self.title = title
        self.sourceReceipt = sourceReceipt
        self.verdict = verdict
        self.retentionDirectory = retentionDirectory
    }

    public func toJSON() -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id),
            "url": .string(url),
            "text": .string(text),
            "createdAt": .string(createdAt),
            "untrusted_remote_data": .bool(!text.isEmpty || title != nil),
        ]
        if let coverage { fields["coverage"] = coverage }
        fields["title"] = title.map(JSONValue.string)
        if !text.isEmpty || title != nil {
            fields["agent"] = .string("web")
        }
        if let sourceReceipt { fields["source_receipt"] = sourceReceipt }
        fields.merge(verdict) { _, verdict in verdict }
        fields["receipt_retention"] = SwiftNativeResearchClient.receiptRetentionStatus(in: retentionDirectory)
        return .object(fields)
    }
}
