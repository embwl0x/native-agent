import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
// Blueprint: | `SystemSpotlightIndexClient.swift` | System Spotlight writes, removals and expiry projection |

public final class SystemSpotlightIndexClient: SpotlightIndexClient, Sendable {
    public init() {}

    public func index(_ items: [SpotlightItem]) async throws {
        let mapped: [CSSearchableItem] = items.map { item in
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = item.title
            attrs.contentDescription = item.contentDescription
            attrs.keywords = item.keywords
            let searchable = CSSearchableItem(
                uniqueIdentifier: item.id,
                domainIdentifier: item.domainIdentifier,
                attributeSet: attrs
            )
            // Core Spotlight drops an item after a month unless told otherwise; a memory without its own expiry stays until it changes.
            searchable.expirationDate = item.expirationDate ?? .distantFuture
            return searchable
        }
        try await CSSearchableIndex.default().indexSearchableItems(mapped)
    }

    public func delete(ids: [String]) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ids)
    }

    public func deleteAll(domainIdentifier: String) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
    }
}
