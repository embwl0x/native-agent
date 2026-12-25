import Foundation
import NativeAgentShared
// Blueprint: | `PhonePlaceHistory.swift` | Read and retain bounded phone place history |

public enum PhonePlaceHistory {
    static let relativePath = "mobile/place-events.json"
    public static func url(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent(relativePath) }
    private static func saved(_ dataRoot: URL) -> Kept<[PhonePlaceEvent]> { .at(url(dataRoot), empty: [], form: .json()) }
    public static func read(_ dataRoot: URL) throws -> [PhonePlaceEvent] { try saved(dataRoot).read() }
    public static func record(_ event: PhonePlaceEvent, dataRoot: URL) throws {
        let isNew = try saved(dataRoot).edit { events -> Bool in
            guard !events.contains(where: { $0.id == event.id }) else { return false }
            events = Array((events + [event]).sorted { $0.timestamp < $1.timestamp }.suffix(64))
            return events.contains { $0.id == event.id }
        }
        guard isNew else { return }
        NotificationCenter.default.post(PhoneSenseHistory.Changed(dataRoot: dataRoot, source: nil, timestamp: nil), subject: dataRoot as NSURL)
    }
}
