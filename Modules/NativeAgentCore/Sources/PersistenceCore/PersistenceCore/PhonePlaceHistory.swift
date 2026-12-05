import Foundation
import NativeAgentShared
// Blueprint: | `PhonePlaceHistory.swift` | Read and retain bounded phone place history |

public enum PhonePlaceHistory {
    public static func url(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent("mobile/place-events.json") }
    public static func read(_ dataRoot: URL) throws -> [PhonePlaceEvent] {
        let file = url(dataRoot)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([PhonePlaceEvent].self, from: Data(contentsOf: file))
    }
    public static func record(_ event: PhonePlaceEvent, dataRoot: URL) throws {
        var events = try read(dataRoot)
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.append(event)
        events = Array(events.sorted { $0.timestamp < $1.timestamp }.suffix(64))
        let file = url(dataRoot)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(events).write(to: file, options: .atomic)
        NotificationCenter.default.post(PhoneSenseHistory.Changed(dataRoot: dataRoot, source: nil, timestamp: nil), subject: dataRoot as NSURL)
    }
}
