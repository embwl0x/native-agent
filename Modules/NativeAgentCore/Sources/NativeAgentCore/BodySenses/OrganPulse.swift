import Foundation
import Synchronization

// Blueprint: | `OrganPulse.swift` | `OrganPulse` beats and recording hook; `OrganRecord` derives deviation from the record's newest beats |

public struct OrganPulse: Sendable, Equatable {
    public enum Outcome: String, Sendable { case worked, nothing, held, off, busy, failed, stopped }

    public struct Progress: Codable, Sendable, Equatable {
        public let receiptID: UUID
        public let generation: String
        public let captured: [String]
        public let moved: [String]
        public let remaining: [String]

        package init(receiptID: UUID, generation: UInt64, captured: [String], moved: [String], remaining: [String]) {
            self.receiptID = receiptID
            self.generation = String(generation)
            self.captured = captured
            self.moved = moved
            self.remaining = remaining
        }
    }

    public let organ: String
    public let at: Date
    public let outcome: Outcome
    public let note: String
    public let yield: Int?
    public let cadence: TimeInterval?
    public let progress: Progress?

    public init(organ: String, at: Date, outcome: Outcome, note: String, yield: Int? = nil, cadence: TimeInterval?,
                progress: Progress? = nil) {
        self.organ = organ
        self.at = at
        self.outcome = outcome
        self.note = note
        self.yield = yield
        self.cadence = cadence
        self.progress = progress
    }

    public static func record(_ organ: String, _ outcome: Outcome, note: String = "", yield: Int? = nil,
                              cadence: TimeInterval? = nil, progress: Progress? = nil) {
        let at = Date()
        let pulse = OrganPulse(organ: organ, at: at, outcome: outcome, note: note, yield: yield, cadence: cadence, progress: progress)
        sink.withLock { $0 }?.receive(pulse)
    }

    public var isOff: Bool { outcome == .off }

    public func isOverdue(now: Date, launchedAt: Date) -> Bool {
        guard !isOff, let cadence else { return false }
        return now.timeIntervalSince(max(at, launchedAt)) > 2 * cadence
    }

    public static func recordOff(_ organ: String, because reason: String) {
        record(organ, .off, note: reason)
    }

    public static func recordStarting(_ organ: String, cadence: TimeInterval) {
        record(organ, .held, note: "starting", cadence: cadence)
    }

    public static func record(_ organ: String, found: Int, note: String, cadence: TimeInterval? = nil) {
        record(organ, found > 0 ? .worked : .nothing, note: note, yield: found, cadence: cadence)
    }

    public static func install(_ receive: @escaping @Sendable (OrganPulse) -> Void) {
        sink.withLock { $0 = Sink(receive: receive) }
    }

    private struct Sink: Sendable {
        let receive: @Sendable (OrganPulse) -> Void
    }
    private static let sink = Mutex<Sink?>(nil)
}

public struct OrganRecord: Sendable, Equatable {
    public static let capacity = 32
    public static let precisionFloor = 5

    public let organ: String
    public let beats: [OrganPulse]
    public let latest: OrganPulse

    public init?(organ: String, beats: [OrganPulse]) {
        guard let latest = beats.last else { return nil }
        self.organ = organ
        self.beats = beats
        self.latest = latest
    }

    public struct Deviation: Sendable, Equatable {
        public enum Kind: String, Sendable, Codable { case missed, failed, stuck, offRecord }
        public let kind: Kind
        public let why: String
        public let since: Date
        public let size: Int
    }

    public func deviation(now: Date, launchedAt: Date) -> Deviation? {
        if latest.isOff { return nil }
        if latest.isOverdue(now: now, launchedAt: launchedAt), let cadence = latest.cadence {
            return Deviation(kind: .missed, why: "silent since \(Self.clock(latest.at, now: now)); it beats every \(Self.span(cadence))",
                             since: latest.at, size: Int(now.timeIntervalSince(max(latest.at, launchedAt)) / cadence))
        }
        if latest.outcome == .failed {
            let run = trailingRun { $0.outcome == .failed }
            return Deviation(kind: .failed, why: "failed \(Self.times(run, since: now)): \(latest.note)", since: run[run.startIndex].at, size: run.count)
        }
        guard beats.count >= Self.precisionFloor else { return nil }
        let held = trailingRun { $0.outcome == .held && $0.note == latest.note }
        if latest.outcome == .held, held.count >= 3 {
            return Deviation(kind: .stuck, why: "held \(Self.times(held, since: now)): \(latest.note)", since: held[held.startIndex].at, size: held.count)
        }
        guard let lastWorked = beats.lastIndex(where: { $0.outcome == .worked }), beats[lastWorked].yield == 0 else { return nil }
        let before = Self.workedYields(beats[..<lastWorked])
        guard before.count >= Self.precisionFloor, let usual = Self.median(before), usual > 0 else { return nil }
        return Deviation(kind: .offRecord, why: unsafe "produced nothing at \(Self.clock(beats[lastWorked].at, now: now)); it usually produces "
            + (usual.rounded() == usual ? String(Int(usual)) : String(format: "%.1f", usual)), since: beats[lastWorked].at, size: 1)
    }

    private func trailingRun(_ matches: (OrganPulse) -> Bool) -> ArraySlice<OrganPulse> {
        beats[(beats.lastIndex { !matches($0) }.map { $0 + 1 } ?? 0)...]
    }

    private static func workedYields(_ beats: some Sequence<OrganPulse>) -> [Double] {
        beats.compactMap { $0.outcome == .worked ? $0.yield.map(Double.init) : nil }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    private static func times(_ run: ArraySlice<OrganPulse>, since now: Date) -> String {
        guard let first = run.first else { return "" }
        let at = clock(first.at, now: now)
        switch run.count {
        case 1: return "at \(at)"
        case 2: return "twice since \(at)"
        default: return "\(run.count) times since \(at)"
        }
    }

    static func clock(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }

    static func span(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<120: "\(Int(seconds)) seconds"
        case ..<7_200: "\(Int(seconds / 60)) minutes"
        case ..<172_800: "\(Int(seconds / 3_600)) hours"
        default: "\(Int(seconds / 86_400)) days"
        }
    }
}
