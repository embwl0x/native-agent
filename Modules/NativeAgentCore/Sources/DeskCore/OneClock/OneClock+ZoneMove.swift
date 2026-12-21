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
            let bytes: Data?
            do { bytes = try Data(contentsOf: url) }
            catch CocoaError.fileReadNoSuchFile { bytes = nil }
            let stored = try bytes.map { try JSONDecoder().decode(ZoneRecord.self, from: $0) }
            if let stored {
                guard TimeZone(identifier: stored.zone) != nil, (stored.from == nil) == (stored.movedAt == nil),
                      stored.from.map({ TimeZone(identifier: $0) != nil }) != false else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            var record = stored ?? ZoneRecord(zone: zone.identifier)
            if let stored, stored.zone != zone.identifier {
                let attributes = try FileManager.default.attributesOfItem(atPath: "/etc/localtime")
                guard let set = attributes[.modificationDate] as? Date else { throw CocoaError(.fileReadCorruptFile) }
                record = ZoneRecord(zone: zone.identifier, from: stored.zone, movedAt: min(set, now))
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
