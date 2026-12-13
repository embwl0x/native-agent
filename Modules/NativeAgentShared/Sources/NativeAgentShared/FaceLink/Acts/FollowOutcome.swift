import Foundation
// Blueprint: | `FollowOutcome.swift` | Ownership result of a pointer follow request |

public enum FollowOutcome: String, Codable, Sendable { case tookBack, kept }

public struct FollowSettlement: Codable, Sendable {
    public let id: UUID
    public let origin: String
    public let landing: String
    public let outcome: FollowOutcome

    public init(origin: String, landing: String, outcome: FollowOutcome) {
        id = UUID()
        self.origin = origin
        self.landing = landing
        self.outcome = outcome
    }

    public static func journal(in dataRoot: URL) -> URL { dataRoot.appendingPathComponent("follow-pending.json") }

    public static func pending(at file: URL) throws -> [Self] {
        do { return try JSONDecoder().decode([Self].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }
}
