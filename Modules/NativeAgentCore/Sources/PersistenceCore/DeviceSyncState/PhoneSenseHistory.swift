import Foundation
import NativeAgentShared

// Blueprint: | `PhoneSenseHistory.swift` | Bounded phone evidence preserves each source and the first movement after known Mac input. |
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
        guard events.filter(\.isSetup).max(by: { $0.timestamp < $1.timestamp })?.permitsLocationFix == true,
              let fix = events.filter({ !$0.isSetup }).max(by: { $0.timestamp < $1.timestamp }),
              fix.value == "known", (0...freshFor).contains(now.timeIntervalSince(fix.timestamp)) else { return nil }
        guard let location = fix.observedLocation else {
            throw PersistenceCoreError.ioFailure("The phone's latest location has no readable coordinates.")
        }
        return .object(["status": .string("ok"), "effects": .string("none"), "source": .string("iPhone Location sense"),
            "latitude": .double(location.latitude), "longitude": .double(location.longitude), "accuracy_m": .double(location.accuracy),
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
        let opening = "The user sent this from the phone."
        do {
            let events = try read(root)
            func on(_ source: PhoneSenseEvent.Source) -> Bool {
                events.filter { $0.source == source && $0.isSetup }.max { $0.timestamp < $1.timestamp }?.setup?.enabled != false
            }
            var readings = PhoneSenseEvent.Source.allCases.filter { $0 != .location && on($0) }.compactMap { source -> String? in
                guard let latest = events.filter({ $0.source == source && !$0.isSetup }).max(by: { $0.timestamp < $1.timestamp }),
                      (0...freshFor).contains(now.timeIntervalSince(latest.timestamp)) else { return nil }
                return observationLine(latest, now: now)
            }
            if on(.places), let place = try PhonePlaceHistory.read(root).max(by: { $0.timestamp < $1.timestamp }),
               (0...freshFor).contains(now.timeIntervalSince(place.timestamp)) {
                let crossing = place.transition == .left ? "left" : "at"
                readings.append("phone \(crossing) \(String(reflecting: place.name)) at \(local(place.timestamp))")
            }
            let more = "app {page:\"pairing\",item:\"phone-senses\"} reads older readings and what is off."
            guard !readings.isEmpty else { return "\(opening) No phone reading is fresh; \(more)" }
            return "\(opening) Fresh phone readings: \(readings.joined(separator: "; ")). These are for knowing, not for reporting; \(more)"
        } catch {
            return "\(opening) The phone's readings could not be read: \(error.localizedDescription)"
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
    package static func record(_ event: PhoneSenseEvent, dataRoot: URL, retainingDeparture: ([PhoneSenseEvent]) -> PhoneSenseEvent?) throws {
        var events = try read(dataRoot)
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.append(event)
        let latest = PhoneSenseEvent.Source.allCases.flatMap { source in
            [false, true].compactMap { setup in
                events.filter { $0.source == source && $0.isSetup == setup }.max { $0.timestamp < $1.timestamp }
            }
        }
        var kept = latest
        if let departure = retainingDeparture(events), !kept.contains(where: { $0.id == departure.id }) { kept.append(departure) }
        let ids = Set(kept.map(\.id))
        events = Array(events.filter { !ids.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }.suffix(64 - kept.count)) + kept
        guard events.contains(where: { $0.id == event.id }) else { return }
        let file = url(dataRoot)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(events).write(to: file, options: .atomic)
        NotificationCenter.default.post(Changed(dataRoot: dataRoot, source: event.source.rawValue, timestamp: event.timestamp), subject: dataRoot as NSURL)
    }
}
