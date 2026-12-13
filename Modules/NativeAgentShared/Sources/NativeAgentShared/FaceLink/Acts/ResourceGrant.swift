import Foundation
// Blueprint: | `ResourceGrant.swift` | Named resource grant, access mode and checked bookmark resolution |

public struct ResourceGrant: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var bookmark: Data
    public var writable: Bool
    public init(id: UUID, name: String, bookmark: Data, writable: Bool) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
        self.writable = writable
    }

    #if os(macOS)
    public enum ResolutionError: Error {
        case stale
    }

    public func resolveURL() throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw ResolutionError.stale }
        return url
    }
    #endif
}
