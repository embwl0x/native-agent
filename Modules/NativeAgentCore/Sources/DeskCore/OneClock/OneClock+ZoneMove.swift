import Foundation
import PersistenceCore
import Synchronization
// Blueprint: | `OneClock+ZoneMove.swift` | Remember the zone the Mac's clock was last read in, and where and when it moved from, for half a day |

extension OneClock {
    private static let zoneRecordLock = Mutex(())

    private struct ZoneRecord: Codable {
        var zone: String
        var from: String?
        var movedAt: Date?
    }

    public static func zoneMove(dataRoot: URL, now: Date = Date(), zone: TimeZone = .current) throws -> (from: TimeZone, at: Date)? {
        let url = dataRoot.appendingPathComponent("clock/zone.json")
        return try zoneRecordLock.withLock { _ in
            let stored = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ZoneRecord.self, from: $0) }.flatMap { saved in
                TimeZone(identifier: saved.zone) != nil && (saved.from == nil) == (saved.movedAt == nil)
                    && saved.from.map { TimeZone(identifier: $0) != nil } != false ? saved : nil
            }
            var record = stored ?? ZoneRecord(zone: zone.identifier)
            if let stored, stored.zone != zone.identifier {
                let set = (try? FileManager.default.attributesOfItem(atPath: "/etc/localtime"))?[.modificationDate] as? Date
                record = ZoneRecord(zone: zone.identifier, from: stored.zone, movedAt: min(set ?? now, now))
            }
            if stored?.zone != zone.identifier {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(record).write(to: url, options: .atomic)
            }
            guard let from = record.from.flatMap(TimeZone.init(identifier:)), let at = record.movedAt,
                  now.timeIntervalSince(at) < 12 * 3600 else { return nil }
            return (from, at)
        }
    }
}
