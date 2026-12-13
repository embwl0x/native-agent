import Foundation
// Blueprint: | `SpotlightIndexClient.swift` | Spotlight index port and item contract |

public struct SpotlightItem: Sendable, Codable, Equatable {
    public let id: String
    public let title: String
    public let contentDescription: String
    public let keywords: [String]
    public let domainIdentifier: String
    public let expirationDate: Date?

    public init(
        id: String,
        title: String,
        contentDescription: String,
        keywords: [String],
        domainIdentifier: String,
        expirationDate: Date?
    ) {
        self.id = id
        self.title = title
        self.contentDescription = contentDescription
        self.keywords = keywords
        self.domainIdentifier = domainIdentifier
        self.expirationDate = expirationDate
    }
}

public protocol SpotlightIndexClient: Sendable {
    func index(_ items: [SpotlightItem]) async throws
    func delete(ids: [String]) async throws
    func deleteAll(domainIdentifier: String) async throws
}
