import Foundation
import PersistenceCore
// Blueprint: | `AgentDiscoveryOffer.swift` | Retain and update checked peer discovery offers |

public struct AgentDiscoveryOffer: Codable, Sendable, Equatable {
    public var name: String
    public var version: String?
    public var offeredAt: Date?
    public var declinedAt: Date?
    public var connectedAt: Date?
    var disconnectedPeerIDs: [String]?

    public init(name: String) { self.name = name }

    public static func url(_ root: URL) -> URL { root.appendingPathComponent("agents/discovery.json") }
    public static func read(_ root: URL) -> [String: Self]? {
        try? checkedRead(root)
    }
    public static func checkedRead(_ root: URL) throws -> [String: Self] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode([String: Self].self, from: Data(contentsOf: url(root))) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
    }
    public static func write(_ offers: [String: Self], _ root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try DurableFiles.writeDataAtomicDurable(encoder.encode(offers), to: url(root))
    }

    public var open: Bool { offeredAt != nil && declinedAt == nil && connectedAt == nil }
}
