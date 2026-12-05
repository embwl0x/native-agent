import Foundation
// Blueprint: | `OneClock+ZoneMove.swift` | Remember the zone the Mac's clock was last read in, and where and when it moved from, for half a day |

extension OneClock {
    private struct ZoneRecord: Codable {
        var zone: String
        var from: String?
        var movedAt: Date?
    }

    /// The zone the Mac's clock moved from and when, while that move is under twelve hours old.
    public static func zoneMove(dataRoot: URL, now: Date = Date(), zone: TimeZone = .current) -> (from: TimeZone, at: Date)? {
        let url = dataRoot.appendingPathComponent("clock/zone.json")
        let stored = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ZoneRecord.self, from: $0) }
        var record = stored ?? ZoneRecord(zone: zone.identifier)
        if stored?.zone != zone.identifier {
            if let stored {
                // macOS rewrites this link when the zone is set, so its date is the move, even one made while the app was quit.
                let set = (try? FileManager.default.attributesOfItem(atPath: "/etc/localtime"))?[.modificationDate] as? Date
                record = ZoneRecord(zone: zone.identifier, from: stored.zone, movedAt: min(set ?? now, now))
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(record).write(to: url, options: .atomic)
        }
        guard let from = record.from.flatMap(TimeZone.init(identifier:)), let at = record.movedAt,
              now.timeIntervalSince(at) < 12 * 3600 else { return nil }
        return (from, at)
    }
}
