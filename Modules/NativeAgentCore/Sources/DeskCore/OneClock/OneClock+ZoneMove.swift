import Foundation
import PersistenceCore
// Blueprint: | `OneClock+ZoneMove.swift` | Remember the zone the Mac's clock was last read in, and where and when it moved from, for half a day |

extension OneClock {
    private struct ZoneRecord: Codable, Equatable {
        var zone: String
        var from: String?
        var movedAt: Date?
    }

    public static func zoneMove(dataRoot: URL, now: Date = Date(), zone: TimeZone = .current) throws -> (from: TimeZone, at: Date)? {
        let saved = Kept<ZoneRecord?>.at(dataRoot.appendingPathComponent("clock/zone.json"), empty: nil, form: .json { record in
            guard let record, TimeZone(identifier: record.zone) != nil, (record.from == nil) == (record.movedAt == nil),
                  record.from.map({ TimeZone(identifier: $0) != nil }) != false else {
                throw CocoaError(.fileReadCorruptFile)
            }
        })
        let record = try saved.edit { record -> ZoneRecord in
            guard let stored = record else {
                let first = ZoneRecord(zone: zone.identifier)
                record = first
                return first
            }
            guard stored.zone != zone.identifier else { return stored }
            let attributes = try FileManager.default.attributesOfItem(atPath: "/etc/localtime")
            guard let set = attributes[.modificationDate] as? Date else { throw CocoaError(.fileReadCorruptFile) }
            let moved = ZoneRecord(zone: zone.identifier, from: stored.zone, movedAt: min(set, now))
            record = moved
            return moved
        }
        guard let from = record.from.flatMap(TimeZone.init(identifier:)), let at = record.movedAt,
              now.timeIntervalSince(at) < 12 * 3600 else { return nil }
        return (from, at)
    }
}
