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
    package struct Latest {
        package private(set) var setups: [PhoneSenseEvent.Source: PhoneSenseEvent] = [:]
        package private(set) var readings: [PhoneSenseEvent.Source: PhoneSenseEvent] = [:]

        package init(_ events: [PhoneSenseEvent]) {
            for event in events {
                let source = event.source
                let previous = event.isSetup ? setups[source] : readings[source]
                if let previous, previous.timestamp >= event.timestamp { continue }
                if event.isSetup { setups[source] = event }
                else { readings[source] = event }
            }
        }

        package var orderedSetups: [PhoneSenseEvent] { PhoneSenseEvent.Source.allCases.compactMap { setups[$0] } }
    }

    static let relativePath = "mobile/sense-events.json"
    public static func url(_ root: URL) -> URL { root.appendingPathComponent(relativePath) }
    private static func saved(_ root: URL) -> Kept<[PhoneSenseEvent]> {
        let file = url(root)
        return .at(file, empty: [], form: .json { events in
            guard events.count <= 64, events.allSatisfy(\.isValid) else {
                throw PersistenceCoreError.ioFailure("Phone sense history contains invalid evidence; preserve and repair \(file.path).")
            }
        })
    }
    public static func read(_ root: URL) throws -> [PhoneSenseEvent] { try saved(root).read() }
    public static func freshLocation(_ root: URL, now: Date = Date()) throws -> JSONValue? {
        let latest = Latest(try read(root))
        guard latest.setups[.location]?.permitsLocationFix == true,
              let fix = latest.readings[.location],
              fix.value == "known", (0...freshFor).contains(now.timeIntervalSince(fix.timestamp)) else { return nil }
        guard let location = fix.observedLocation else {
            throw PersistenceCoreError.ioFailure("The phone's latest location has no readable coordinates.")
        }
        return try PlaceFix(latitude: location.latitude, longitude: location.longitude, accuracyM: location.accuracy, source: "iPhone Location sense",
            at: fix.timestamp.formatted(.iso8601), ageSeconds: Int64(now.timeIntervalSince(fix.timestamp))).read()
    }
    public static func observationLine(_ event: PhoneSenseEvent, now: Date = Date()) -> String {
        let fresh = (0...freshFor).contains(now.timeIntervalSince(event.timestamp))
        return "phone \(event.source.title) \(event.value)"
            + (event.confidence.map { " (\($0) confidence)" } ?? "")
            + (event.activityBeganAt.map { "; activity began \(local($0))" } ?? "")
            + (event.activityUnderwayAt.map { "; already under way at \(local($0)), beginning unknown" } ?? "")
            + (event.summary.map { "; \($0)" } ?? "")
            + " at \(local(event.timestamp)) (phone \(event.source.title)"
            + (event.source == .focus && event.value == "on" ? ", kind not shared by iOS" : "")
            + (event.source == .battery && Int(event.value) != nil ? ", percent" : "")
            + (fresh ? "" : ", current unknown") + ")"
    }
    public static func inHand(_ root: URL, now: Date = Date()) -> String {
        let opening = "The user sent this from the phone."
        do {
            let latest = Latest(try read(root))
            func on(_ source: PhoneSenseEvent.Source) -> Bool { latest.setups[source]?.setup?.enabled != false }
            var readings = PhoneSenseEvent.Source.allCases.compactMap { source -> String? in
                guard source != .location, on(source), let reading = latest.readings[source],
                      (0...freshFor).contains(now.timeIntervalSince(reading.timestamp)) else { return nil }
                return observationLine(reading, now: now)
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
        NativeTimestampFormat.zoned(date, in: .current)
    }

    public static func setupLines(_ root: URL, now: Date = Date()) throws -> [String] {
        let latest = Latest(try read(root))
        let checkedAt = setupCheckedAt(root, setups: latest.orderedSetups)
        return PhoneSenseEvent.Source.allCases.flatMap { source -> [String] in
            var lines = [latest.setups[source].map {
                let checked = confirmedAt($0, checkedAt: checkedAt)
                return "\(source.title): \($0.setup!.line); last changed \($0.timestamp.formatted(.iso8601)), last checked \(checked.formatted(.iso8601))"
                    + ((0...freshFor).contains(now.timeIntervalSince(checked)) ? "" : "; current setup unconfirmed")
            } ?? """
                \(source.title): setup not reported yet; open the paired phone app with the Mac connected. Missing evidence does not mean off or \
                permission denied.
                """]
            if let reading = latest.readings[source] {
                lines.append("phone \(source.title) \(reading.value)" + (reading.confidence.map { " (\($0) confidence)" } ?? "")
                    + (reading.summary.map { "; \($0)" } ?? "") + " at \(reading.timestamp.formatted(.iso8601))"
                    + ((0...freshFor).contains(now.timeIntervalSince(reading.timestamp)) ? "" : "; current unknown"))
            } else if source != .places { lines.append(
                "\(source.title): no observation received; use its setup steps below, then open the phone app. Silence is not a verdict.") }
            return lines
        }
    }
    package static func record(_ event: PhoneSenseEvent, dataRoot: URL, retainingDeparture: ([PhoneSenseEvent]) -> PhoneSenseEvent?) throws {
        let isNew = try saved(dataRoot).edit { events -> Bool in
            guard !events.contains(where: { $0.id == event.id }) else { return false }
            let known = events + [event]
            let latest = Latest(known)
            var kept = PhoneSenseEvent.Source.allCases.flatMap { source in
                [latest.readings[source], latest.setups[source]].compactMap { $0 }
            }
            if let departure = retainingDeparture(known), !kept.contains(where: { $0.id == departure.id }) { kept.append(departure) }
            let ids = Set(kept.map(\.id))
            let next = Array(known.filter { !ids.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }.suffix(64 - kept.count)) + kept
            guard next.contains(where: { $0.id == event.id }) else { return false }
            events = next
            return true
        }
        guard isNew else { return }
        NotificationCenter.default.post(Changed(dataRoot: dataRoot, source: event.source.rawValue, timestamp: event.timestamp), subject: dataRoot as NSURL)
    }
}
