import Foundation
import NativeAgentShared

// Blueprint: | `PhoneSenseHistory.swift` | Bounded phone evidence preserves each source and first movement. |
public enum PhoneSenseHistory {
    public static let freshFor: TimeInterval = 15 * 60
    public struct Changed: NotificationCenter.AsyncMessage {
        public typealias Subject = NSURL
        public let dataRoot: URL
        public let source: String?
        public let timestamp: Date?
    }
    public static func url(_ root: URL) -> URL { root.appendingPathComponent("mobile/sense-events.json") }
    public static func read(_ root: URL) throws -> [PhoneSenseEvent] {
        let file = url(root)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let events = try JSONDecoder().decode([PhoneSenseEvent].self, from: Data(contentsOf: file))
        guard events.count <= 64, events.allSatisfy(\.isValid) else {
            throw PersistenceCoreError.ioFailure("Phone sense history contains invalid evidence; preserve and repair \(file.path).")
        }
        return events
    }
    public static func freshLocation(_ root: URL, now: Date = Date()) throws -> JSONValue? {
        let events = try read(root).filter { $0.source == .location }
        guard let setup = events.filter(\.isSetup).max(by: { $0.timestamp < $1.timestamp })?.setup,
              setup.enabled == true, ["always", "while using the app"].contains(setup.permission),
              let fix = events.filter({ !$0.isSetup }).max(by: { $0.timestamp < $1.timestamp }),
              fix.value == "known", (0...freshFor).contains(now.timeIntervalSince(fix.timestamp)) else { return nil }
        guard let words = fix.summary?.split(separator: " "), words.count == 7,
              words[0] == "latitude", words[1].hasSuffix(","), words[2] == "longitude", words[3].hasSuffix(","),
              words[4] == "within", words[6] == "m",
              let latitude = Double(words[1].dropLast()), (-90...90).contains(latitude),
              let longitude = Double(words[3].dropLast()), (-180...180).contains(longitude),
              let accuracy = Double(words[5]), accuracy.isFinite, accuracy >= 0 else {
            throw PersistenceCoreError.ioFailure("The phone's latest location has no readable coordinates.")
        }
        return .object(["status": .string("ok"), "effects": .string("none"), "source": .string("iPhone Location sense"),
            "latitude": .double(latitude), "longitude": .double(longitude), "accuracy_m": .double(accuracy),
            "at": .string(fix.timestamp.formatted(.iso8601)), "age_seconds": .int(Int64(now.timeIntervalSince(fix.timestamp)))])
    }
    public static func observationLine(_ event: PhoneSenseEvent, now: Date = Date()) -> String {
        let fresh = (0...freshFor).contains(now.timeIntervalSince(event.timestamp))
        return "phone \(event.source.title) \(event.value)"
            + (event.confidence.map { " (\($0) confidence)" } ?? "")
            + (event.activityStartedAt.map { "; activity began \(local($0))" } ?? "")
            + (event.summary.map { "; \($0)" } ?? "")
            + " at \(local(event.timestamp)) (phone \(event.source.title)"
            + (event.source == .focus && event.value == "on" ? ", kind not shared by iOS" : "")
            + (event.source == .battery && Int(event.value) != nil ? ", percent" : "")
            + (fresh ? "" : ", current unknown") + ")"
    }
    public static func inHand(_ root: URL, now: Date = Date()) -> String {
        let opening = "The user is on the phone app right now."
        do {
            let events = try read(root)
            func on(_ source: PhoneSenseEvent.Source) -> Bool {
                events.filter { $0.source == source && $0.isSetup }.max { $0.timestamp < $1.timestamp }?.setup?.enabled != false
            }
            // Location is there to look at when wanted, not carried along with every phone message.
            var readings = PhoneSenseEvent.Source.allCases.filter { $0 != .location && on($0) }.compactMap { source -> String? in
                guard let latest = events.filter({ $0.source == source && !$0.isSetup }).max(by: { $0.timestamp < $1.timestamp }),
                      (0...freshFor).contains(now.timeIntervalSince(latest.timestamp)) else { return nil }
                return observationLine(latest, now: now)
            }
            // A place is a standing fact until the next crossing, so it keeps its own time instead of going stale.
            if on(.places), let place = try PhonePlaceHistory.read(root).max(by: { $0.timestamp < $1.timestamp }) {
                let crossing = place.transition == .left ? "left" : "at"
                readings.append("phone \(crossing) \(String(reflecting: place.name)) at \(local(place.timestamp))")
            }
            let more = "app {page:\"pairing\",item:\"phone-senses\"} reads older readings and what is off."
            guard !readings.isEmpty else { return "\(opening) No fresh phone readings came with this message; \(more)" }
            return "\(opening) Fresh from it: \(readings.joined(separator: "; ")). These are for knowing, not for reporting; \(more)"
        } catch {
            return "\(opening) Its readings could not be read: \(error.localizedDescription)"
        }
    }

    private static func local(_ date: Date) -> String {
        NativeTimestampFormat.localInstant(NativeTimestampFormat.plainZulu(date), in: .current)
    }

    public static func setupLines(_ root: URL, now: Date = Date()) throws -> [String] {
        let events = try read(root)
        return PhoneSenseEvent.Source.allCases.flatMap { source -> [String] in
            let setup = events.filter { $0.source == source && $0.isSetup }.max { $0.timestamp < $1.timestamp }
            var lines = [setup.map {
                "\(source.title): \($0.setup!.line); phone setup at \($0.timestamp.formatted(.iso8601))"
                    + ((0...freshFor).contains(now.timeIntervalSince($0.timestamp)) ? "" : "; last reported setup, current setup unconfirmed")
            } ?? """
                \(source.title): setup not reported yet; open the paired phone app with the Mac connected. Missing evidence does not mean off or \
                permission denied.
                """]
            if let reading = events.filter({ $0.source == source && !$0.isSetup }).max(by: { $0.timestamp < $1.timestamp }) {
                lines.append("phone \(source.title) \(reading.value)" + (reading.confidence.map { " (\($0) confidence)" } ?? "")
                    + (reading.summary.map { "; \($0)" } ?? "") + " at \(reading.timestamp.formatted(.iso8601))"
                    + ((0...freshFor).contains(now.timeIntervalSince(reading.timestamp)) ? "" : "; current unknown"))
            } else if source != .places { lines.append(
                "\(source.title): no observation received; use its setup steps below, then open the phone app. Silence is not a verdict.") }
            return lines
        }
    }
    public static func record(_ event: PhoneSenseEvent, dataRoot: URL, afterPersonInput: Date?) throws {
        var events = try read(dataRoot)
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.append(event)
        // Keep every source's latest evidence even through a flood of another source.
        let latest = PhoneSenseEvent.Source.allCases.flatMap { source in
            [false, true].compactMap { setup in
                events.filter { $0.source == source && $0.isSetup == setup }.max { $0.timestamp < $1.timestamp }
            }
        }
        // Preserve the current absence's first movement through the cap. The Mac input owner supplies its current fact; no copied presence latch.
        let firstMovement = events.filter { observation in
            observation.isMovement
                && (afterPersonInput.map { observation.timestamp > $0 } ?? true)
        }.min { $0.timestamp < $1.timestamp }
        var kept = latest
        if let firstMovement, !kept.contains(where: { $0.id == firstMovement.id }) { kept.append(firstMovement) }
        let ids = Set(kept.map(\.id))
        events = Array(events.filter { !ids.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }.suffix(64 - kept.count)) + kept
        guard events.contains(where: { $0.id == event.id }) else { return }
        let file = url(dataRoot)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(events).write(to: file, options: .atomic)
        NotificationCenter.default.post(Changed(dataRoot: dataRoot, source: event.source.rawValue, timestamp: event.timestamp), subject: dataRoot as NSURL)
    }
}
