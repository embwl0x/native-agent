import Foundation
import Synchronization

// Blueprint: | `OrganBody.swift` | `OrganBody`: the one body projection (each organ's line, deviation and last completed pass), the felt-memory rule, told faults a pass cleared, and the body read hook |

public struct OrganBody: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public let organ: String
        public let latest: OrganPulse
        public let deviation: OrganRecord.Deviation?
        public let next: Date?
        public let passed: Date?
        public let passedAfterFault: Bool

        public func words(now: Date) -> String {
            let name = OrganBody.name(organ)
            if let deviation { return name + " " + deviation.why }
            if latest.isOff { return name + " is off: " + latest.note }
            var words = name + " " + latest.outcome.rawValue + " at " + OrganRecord.clock(latest.at, now: now)
            if !latest.note.isEmpty { words += " (" + latest.note + ")" }
            if let next { words += "; next by " + OrganRecord.clock(next, now: now) }
            return words
        }
    }

    public let at: Date
    public let lines: [Line]
    public let unreadable: [String: String]

    public init(records: [OrganRecord], unreadable: [String: String], now: Date, launchedAt: Date) {
        at = now
        self.unreadable = unreadable
        lines = records.map { record in
            let latest = record.latest
            let next = latest.isOff ? nil : latest.cadence.map { max(latest.at, launchedAt).addingTimeInterval($0) }
            let pass = record.beats.lastIndex { $0.outcome == .worked || $0.outcome == .nothing }
            let fault = record.beats.lastIndex { $0.outcome == .failed || $0.outcome == .held }
            return Line(organ: record.organ, latest: latest, deviation: record.deviation(now: now, launchedAt: launchedAt), next: next,
                        passed: pass.map { record.beats[$0].at }, passedAfterFault: pass.map { $0 > (fault ?? -1) } ?? false)
        }.sorted { ($0.deviation == nil ? 1 : 0, $0.organ) < ($1.deviation == nil ? 1 : 0, $1.organ) }
    }

    public var felt: [Line] { lines.filter { $0.deviation != nil } }

    public static func name(_ organ: String) -> String {
        organ.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
    }


    public struct Mark: Codable, Sendable, Equatable {
        public let kind: OrganRecord.Deviation.Kind
        public let since: Date
        public let size: Int

        public init(_ deviation: OrganRecord.Deviation) {
            kind = deviation.kind
            since = Self.second(deviation.since)
            size = deviation.size
        }

        public func names(_ deviation: OrganRecord.Deviation) -> Bool {
            kind == deviation.kind && since == Self.second(deviation.since)
        }

        private static func second(_ date: Date) -> Date {
            Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        }
    }

    public func unfelt(_ marks: [String: Mark]) -> [Line] {
        felt.filter { line in
            guard let deviation = line.deviation, let mark = marks[line.organ], mark.names(deviation) else { return true }
            return deviation.size != mark.size
        }
    }

    public func marks(feeling lines: [Line], over marks: [String: Mark]) -> [String: Mark] {
        let feeling = Set(lines.map(\.organ))
        return felt.reduce(into: [:]) { next, line in
            guard let deviation = line.deviation else { return }
            next[line.organ] = feeling.contains(line.organ) ? Mark(deviation) : marks[line.organ]
        }
    }

    public func recovered(_ marks: [String: Mark]) -> [Line] {
        lines.filter { line in
            guard line.deviation == nil, let mark = marks[line.organ], let passed = line.passed else { return false }
            let second = passed.timeIntervalSince1970.rounded(.down), since = mark.since.timeIntervalSince1970
            return mark.kind == .failed || mark.kind == .stuck ? line.passedAfterFault && second >= since : second > since
        }
    }

    public static let feltLineLimit = 3

    public static func feltLine(_ lines: [Line], recovered: [Line] = [], now: Date = Date()) -> String? {
        guard !lines.isEmpty || !recovered.isEmpty else { return nil }
        let shown = lines.prefix(feltLineLimit).compactMap { line in
            line.deviation.map { name(line.organ) + " " + Self.bounded($0.why) }
        }
        let back = recovered.compactMap { line in
            line.passed.map { name(line.organ) + " works again (it passed at " + OrganRecord.clock($0, now: now) + ")" }
        }
        let more = lines.count > shown.count ? ". \(lines.count - shown.count) more in mind.body" : ""
        return "In my body: " + (shown + back).joined(separator: ". ") + more + "."
    }

    private static func bounded(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".;"))
        return line.count > 160 ? String(line.prefix(159)) + "…" : line
    }


    public static func install(_ read: @escaping @Sendable (Date) async throws -> OrganBody) {
        reader.withLock { $0 = Reader(read: read) }
    }

    public static func read(now: Date = Date()) async throws -> OrganBody? {
        guard let read = reader.withLock({ $0 }) else { return nil }
        return try await read.read(now)
    }

    private struct Reader: Sendable {
        let read: @Sendable (Date) async throws -> OrganBody
    }
    private static let reader = Mutex<Reader?>(nil)
}
