import Foundation
import NativeAgentCore
// Blueprint: | `ContextFeedbackState.swift` | `ContextFeedbackState`: what use has taught of each atom, taking events in the order they happened, however late they are saved: utility, activation, decay and reachability. Only an atom an event names is reduced, and only again when its own events change; a memory use requires a judgment, other atoms count deliberate expansion |

struct ContextFeedbackState: Sendable {
    struct Reading: Sendable {
        fileprivate(set) var utility: [ContextAtomID: Double] = [:]
        fileprivate(set) var activation: [ContextAtomID: Double] = [:]
        fileprivate(set) var decay: [ContextAtomID: Double] = [:]
        fileprivate(set) var reachability: [ContextAtomID: Double] = [:]
    }

    private struct Mark: Sendable {
        let ordinal: Int64
        let at: Date
        let bucket: Int64
        let signal: ContextFeedbackSignal
    }

    private struct Taught: Sendable {
        var marks: [Mark] = []
        var standing: Standing?
    }

    private static let retained = 4_096

    private(set) var events: [ContextStoredFeedbackEvent] = []
    private var atoms: [ContextAtomID: Taught] = [:]
    private var read: (generation: ContextGenerationRecord, bucket: Int64, reading: Reading)?

    init(_ events: [ContextStoredFeedbackEvent] = []) {
        for event in events { admit(event) }
    }

    mutating func admit(_ stored: ContextStoredFeedbackEvent) {
        read = nil
        events.insert(stored, at: events.lastIndex { $0.ordinal < stored.ordinal }.map { $0 + 1 } ?? 0)
        let event = stored.event, mark = Mark(ordinal: stored.ordinal, at: event.at, bucket: event.timeBucket, signal: event.signal)
        for id in event.atomIDs {
            var taught = atoms.removeValue(forKey: id) ?? Taught()
            let place = taught.marks.lastIndex { ($0.at, $0.ordinal) < (mark.at, mark.ordinal) }.map { $0 + 1 } ?? 0
            taught.marks.insert(mark, at: place)
            if place < taught.standing?.taken ?? 0 { taught.standing = nil }
            atoms[id] = taught
        }
        while events.count > Self.retained { forget(events.removeFirst()) }
    }

    private mutating func forget(_ stored: ContextStoredFeedbackEvent) {
        for id in stored.event.atomIDs {
            guard var taught = atoms.removeValue(forKey: id) else { continue }
            taught.marks.removeAll { $0.ordinal == stored.ordinal }
            taught.standing = nil
            if !taught.marks.isEmpty { atoms[id] = taught }
        }
    }

    mutating func reading(for generation: ContextStoredGeneration, through bucket: Int64) throws -> Reading {
        if let read, read.generation == generation.generation, read.bucket == bucket { return read.reading }
        let known = atoms.keys.compactMap { id in generation.atoms(id: id).first.map { (id: id, draft: $0.draft) } }
        let now = known.reduce(bucket) { max($0, atoms[$1.id]?.marks.last?.bucket ?? $0) }
        var reading = Reading()
        for (id, draft) in known {
            guard let marks = atoms[id]?.marks else { continue }
            let seed = Seed(utility: draft.recentUsefulness, activation: draft.activation, decay: draft.decayState)
            var standing = atoms[id]?.standing.flatMap { $0.seed == seed ? $0 : nil } ?? Standing(seed)
            for mark in marks[standing.taken...] { try standing.take(mark, of: id) }
            atoms[id]?.standing = standing
            try standing.pass(to: now, of: id)
            guard let reachability = MemoryStrength.reachability(useBuckets: standing.uses, at: now) else { throw Self.unreadable(id) }
            reading.utility[id] = min(1, max(-1, standing.outcomeUtility + standing.retrievalUtility))
            if standing.activation > 0 { reading.activation[id] = standing.activation }
            reading.decay[id] = standing.decay
            reading.reachability[id] = reachability
        }
        read = (generation.generation, bucket, reading)
        return reading
    }

    private static func unreadable(_ id: ContextAtomID) -> ContextFlowStoreError {
        .malformedStoredValue("feedback on \(id.rawValue) is saved at times too far apart to read")
    }

    private struct Seed: Equatable, Sendable {
        let utility: Double
        let activation: Double
        let decay: Double
    }

    private struct Standing: Sendable {
        let seed: Seed
        private(set) var taken = 0
        private(set) var outcomeUtility: Double
        private(set) var retrievalUtility = 0.0
        private(set) var activation: Double
        private(set) var decay: Double
        private(set) var uses: [Int64] = []
        private var bucket: Int64?

        init(_ seed: Seed) {
            (self.seed, outcomeUtility, activation, decay) = (seed, seed.utility, seed.activation, seed.decay)
        }

        mutating func pass(to now: Int64, of id: ContextAtomID) throws {
            guard let last = bucket else {
                bucket = now
                return
            }
            let (elapsed, overflow) = now.subtractingReportingOverflow(last)
            guard !overflow else { throw ContextFeedbackState.unreadable(id) }
            guard elapsed > 0 else { return }
            let kept = pow(0.995, Double(elapsed))
            outcomeUtility *= kept
            retrievalUtility *= kept
            activation *= pow(0.82, Double(elapsed))
            decay *= pow(0.997, Double(elapsed))
            bucket = now
        }

        mutating func take(_ mark: Mark, of id: ContextAtomID) throws {
            try pass(to: mark.bucket, of: id)
            switch mark.signal {
            case .expansion:
                retrievalUtility += 0.025
                activation += 0.12
                decay += 0.035
                uses.append(mark.bucket)
            case .correction(.contradicts):
                outcomeUtility -= 0.45
                activation -= 0.75
                decay -= 0.30
            }
            retrievalUtility = min(0.18, max(0, retrievalUtility))
            outcomeUtility = min(1, max(-1, outcomeUtility))
            activation = min(1, max(-1, activation))
            decay = min(1, max(0, decay))
            taken += 1
        }
    }
}
