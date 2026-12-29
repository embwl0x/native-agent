import Foundation
import PersistenceCore
// Blueprint: | `SenseProvenance.swift` | Sense source provenance and verification identity |

public struct SenseProvenance: Codable, Sendable, Hashable {
    public var senseID: String
    public var version: Int
    public var grownAt: Date?
    public var uses: Int
    public var corrections: Int
    public var origin: SenseOrigin
    public var useCountUnconfirmed: Bool?

    public init(record: SenseRecord) {
        senseID = record.id; version = record.version; grownAt = record.createdAt
        uses = record.uses; corrections = record.corrections
        origin = record.origin
    }

    mutating func counted(_ count: Int?) {
        if let count { uses = count }
        useCountUnconfirmed = count == nil ? true : nil
    }

    public func line(now: Date, readContent: OwnedProgramRunner.ReadContent? = nil) -> String {
        let seconds = grownAt.map { now.timeIntervalSince($0) } ?? .nan
        let whole = seconds.isFinite ? Int(exactly: seconds.rounded(.towardZero)) : nil
        let ago = whole.map { value in
            let age = max(0, value)
            return age < 3600 ? "\(max(1, age / 60))m" : age < 86_400 ? "\(age / 3600)h" : "\(age / 86_400)d"
        }
        let validDate = grownAt.map { $0 >= .distantPast && $0 <= .distantFuture } ?? true
        let source = origin == .builtIn ? "built in" : validDate
            ? ago.map { "grown \($0) ago" } ?? "creation time unavailable" : "invalid creation time"
        let line = "via sense \(senseID) v\(version) · \(source) · used \(uses)× · corrected \(corrections)×"
            + (useCountUnconfirmed == true ? " · use count could not be confirmed" : "")
        readContent?.record(.string(line),
            content: .string("via sense \(senseID) v\(version) · \(origin.rawValue)"))
        return line
    }
}
