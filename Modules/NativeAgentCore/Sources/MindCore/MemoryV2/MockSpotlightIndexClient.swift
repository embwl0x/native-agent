// Blueprint: | `MockSpotlightIndexClient.swift` | Isolated Spotlight backend |

public actor MockSpotlightIndexClient: SpotlightIndexClient {
    public init() {}
    public func index(_ items: [SpotlightItem]) async throws {}
    public func delete(ids: [String]) async throws {}
    public func deleteAll(domainIdentifier: String) async throws {}
}
