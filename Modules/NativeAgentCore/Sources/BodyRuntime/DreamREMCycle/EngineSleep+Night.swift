import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `EngineSleep+Night.swift` | `EngineSleep`: night cursor, decided-trial settlement and durable surprise-window accounting; a night row whose cursors do not read counts through the time it was written |


extension EngineSleep {
    static func night(dataRoot: URL, now: Date = Date(), evidence: SurpriseReading.Capture? = nil) async -> JSONValue {
        let cursor: NightCursor
        do { cursor = try await Self.nightCursor(dataRoot: dataRoot, now: now) }
        catch let failure as NightCursorFailure {
            return Self.night(Findings(revision: Self.revision, gaps: [Self.gap(failure.source, reason: failure.cause)]),
                since: now, through: now, closed: [], folded: [:], attend: false)
        } catch {
            return Self.night(Findings(revision: Self.revision, gaps: [Self.gap("night_cursor", reason: error.localizedDescription)]),
                since: now, through: now, closed: [], folded: [:], attend: false)
        }
        let since = cursor.since, through = cursor.through
        let store = AbilityStore(dataRoot: dataRoot)
        var pending = cursor.pending
        guard since < through else {
            let gap = Self.gap("window", reason: "The clock is at or before the completed night cursor; no window is read or committed.")
            return Self.night(Findings(revision: Self.revision, gaps: [gap]), since: since, through: through, closed: [], folded: [:],
                              attend: false)
        }
        let capture: SurpriseReading.Capture
        let checkLate: Bool
        if let evidence, evidence.covers(since: since, through: through) {
            capture = evidence
            checkLate = true
        } else {
            capture = await SurpriseReading.capture(dataRoot: dataRoot, since: since, through: through)
            checkLate = false
        }
        let window = await capture.slice(dataRoot: dataRoot, since: since, through: through, checkLateCommits: checkLate)
        var found = await Self.findings(dataRoot: dataRoot, since: since, through: through, window: window, capture: capture)

        let closed = Self.closeTrials(store, found: &found)

        let unreadWindow = Self.unread(window)
        var planned = pending?.folds ?? []
        var unattributed = pending?.unattributed ?? [:]
        var foldReady = pending != nil || !unreadWindow
        if pending == nil, foldReady {
            do {
                try AbilityStore.withLock { () throws -> Void in
                    let catalog = try store.catalog()
                    var counts: [String: [String: [String: Int]]] = [:]
                    for surprise in window.surprises {
                        guard case .ability(let part) = surprise.owner else { continue }
                        let versions = catalog.states[part]?.objectValue?["runs"]?.objectValue?["versions"]?.objectValue ?? [:]
                        guard let version = surprise.versionKey(in: versions) else {
                            unattributed[part] = try Self.countSum(unattributed[part] ?? 0, 1)
                            continue
                        }
                        let count = counts[part]?[version]?[surprise.kind] ?? 0
                        counts[part, default: [:]][version, default: [:]][surprise.kind] = try Self.countSum(count, 1)
                    }
                    for part in counts.keys.sorted() {
                        for (version, kinds) in (counts[part] ?? [:]).sorted(by: { $0.key < $1.key }) {
                            planned.append(.init(part: part, version: version, counts: kinds))
                        }
                    }
                    if !planned.isEmpty {
                        let prepared = AbilityStore.SurpriseWindow(since: since, through: through, folds: planned, unattributed: unattributed)
                        try store.prepareSurpriseWindow(prepared)
                        pending = prepared
                    }
                }
            } catch {
                planned = []; unattributed = [:]
                foldReady = false
                found.gaps.append(Self.gap("surprise_fold", reason: error.localizedDescription))
            }
        }
        let attend = Self.revision && found.revision && (found.faults.contains(where: \.unasked) || !found.candidates.isEmpty || !found.lessons.isEmpty || !found.asides.isEmpty
            || !found.comparisons.isEmpty || found.trials.contains(where: \.news))

        var folded: [String: [String: Int]] = [:]
        var failed = Set<String>()
        for fold in planned {
            do {
                try store.recordSurprises(id: fold.part, version: fold.version, counts: fold.counts, since: since, through: through, turn: nil)
                for (kind, count) in fold.counts {
                    folded[fold.part, default: [:]][kind] = try Self.countSum(folded[fold.part]?[kind] ?? 0, count)
                }
            } catch {
                failed.insert(fold.part)
                found.gaps.append(Self.gap("surprise_fold", reason: error.localizedDescription, part: fold.part))
            }
        }
        for (part, count) in unattributed { folded[part, default: [:]]["unattributed"] = count }
        let settled = foldReady && failed.isEmpty
        guard !Task.isCancelled else {
            found.gaps.append(Self.gap("night", reason: "The night stopped before its completion record; rest and the night cursor remain unchanged."))
            return Self.night(found, since: since, through: through, closed: closed, folded: folded, attend: false)
        }
        var row: [String: JSONValue] = [
            "since": .string(NativeTimestampFormat.plainZulu(since)),
            "through": .string(NativeTimestampFormat.plainZulu(settled ? through : since)),
            "parts_since": .string(NativeTimestampFormat.plainZulu(Self.completedHour(since))),
            "parts_through": .string(NativeTimestampFormat.plainZulu(Self.completedHour(settled ? through : since))),
            "attend": .bool(attend), "silent": .bool(Self.silent(found)),
            "closed": .array(closed.map(\.reading)), "folded": Self.folded(folded),
            "faults": .int(Int64(found.faults.count)), "candidates": .int(Int64(found.candidates.count)), "gaps": .int(Int64(found.gaps.count)),
        ]
        do {
            row["gap_details"] = try JSONValue.fromEncodable(found.gaps)
            let data = try JSONValue.object(row).serializedData(pretty: false)
            try await ExperienceStore.at(dataRoot).note([.init(source: Attention.detailSource, at: Date(), subject: "sleep", kind: Attention.nightKind,
                row: data)], durable: true)
        } catch {
            found.gaps.append(Self.gap("night_record", reason: error.localizedDescription))
            return Self.night(found, since: since, through: through, closed: closed, folded: folded, attend: attend)
        }
        if settled, let pending {
            do { try store.finishSurpriseWindow(pending) } catch {
                found.gaps.append(Self.gap("surprise_window", reason: error.localizedDescription))
            }
        }
        return Self.night(found, since: since, through: through, closed: closed, folded: folded, attend: attend)
    }

    static func closeTrials(_ store: AbilityStore, found: inout Findings) -> [ClosedTrial] {
        var closed: [ClosedTrial] = []
        for trial in found.trials {
            let part = trial.part
            let change: AbilityStore.TrialChange
            switch trial.outcome {
            case .judged(.kept): change = .judged(verdict: trial.outcome.name)
            case .superseded: change = .reconcile(by: "stem")
            case .judged(.open) where trial.grounds == nil && trial.told != nil: change = .told(version: trial.version, grounds: nil)
            default: continue
            }
            do {
                let written = try AbilityStore.withLock { () throws -> JSONValue? in
                    guard try AbilityStore.openTrial(id: part, row: store.states()[part])?.version == trial.version else { return nil }
                    return try store.changeTrial(id: part, change, turn: nil)
                }
                if let written, let verdict = AbilityStore.retainedTrialVerdict(written) {
                    closed.append(.init(part: part, verdict: verdict))
                }
            } catch { found.gaps.append(Self.gap("trial_close", reason: error.localizedDescription, part: part)) }
        }

        for baseline in found.baselines {
            do {
                try store.changeTrial(id: baseline.part,
                    .baseline(version: baseline.version, kept: Self.tally(baseline.kept, counting: Self.turnCountUnit,
                        evidence: Self.turnBaselineEvidence)), turn: nil)
            }
            catch { found.gaps.append(Self.gap("trial_baseline", reason: error.localizedDescription, part: baseline.part)) }
        }

        return closed
    }

    struct NightCursor {
        var since: Date
        var through: Date
        var pending: AbilityStore.SurpriseWindow?
    }

    struct NightCursorFailure: LocalizedError {
        let source: String
        let cause: String
        var errorDescription: String? { source + ": " + cause }
    }

    static func nightCursor(dataRoot: URL, now: Date) async throws -> NightCursor {
        let parsed = try await Self.parseNightCursor(dataRoot: dataRoot, now: now)
        if let stale = parsed.stalePending {
            do {
                try AbilityStore(dataRoot: dataRoot).finishSurpriseWindow(stale)
            } catch {
                throw NightCursorFailure(source: "surprise_window", cause: error.localizedDescription)
            }
        }
        return parsed.cursor
    }

    private static func nightRecords(dataRoot: URL, limit: Int? = nil) async throws -> [ExperienceStore.Detail] {
        try await ExperienceStore.at(dataRoot).details(.init(sources: [Attention.detailSource], subjects: ["sleep"],
            kinds: [Attention.nightKind], limit: limit, newestFirst: true))
    }

    private static func nightCursors(_ record: ExperienceStore.Detail) -> (since: Date, through: Date)? {
        guard let row = try? JSONValue.parse(record.row).objectValue,
              let since = row["since"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601),
              let through = row["through"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601), since <= through else { return nil }
        return (since, through)
    }

    static func lastCompletedNight(dataRoot: URL) async throws -> Date? {
        try await nightRecords(dataRoot: dataRoot).first { nightCursors($0).map { $0.since < $0.through } ?? false }?.at
    }

    static func parseNightCursor(
        dataRoot: URL,
        now: Date
    ) async throws -> (cursor: NightCursor, stalePending: AbilityStore.SurpriseWindow?) {
        var through = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        var since = through.addingTimeInterval(-86_400)
        var completed: Date?
        let latest: ExperienceStore.Detail?
        do { latest = try await nightRecords(dataRoot: dataRoot, limit: 1).first }
        catch { throw NightCursorFailure(source: "night_record", cause: error.localizedDescription) }
        if let latest {
            let last = nightCursors(latest)?.through ?? Date(timeIntervalSince1970: latest.at.timeIntervalSince1970.rounded(.down))
            since = last
            completed = last
        }
        var pending: AbilityStore.SurpriseWindow?
        var stalePending: AbilityStore.SurpriseWindow?
        do {
            if let saved = try AbilityStore(dataRoot: dataRoot).pendingSurpriseWindow() {
                if let completed, saved.through <= completed {
                    stalePending = saved
                } else {
                    guard completed == nil || completed == saved.since else {
                        throw ToolFailureError("The prepared surprise window does not meet the completed night cursor.", effects: .none)
                    }
                    pending = saved
                    since = saved.since
                    through = saved.through
                }
            }
        } catch {
            throw NightCursorFailure(source: "surprise_window", cause: error.localizedDescription)
        }
        return (NightCursor(since: since, through: through, pending: pending), stalePending)
    }

    static func steering(_ fault: Fault, dataRoot: URL) -> [String]? {
        guard let steered = fault.steeredBy, !steered.contains(where: { PeerTrust.isUnnamed($0) }),
              steered.isEmpty || !PeerDataTaint(dataRoot: dataRoot, restoring: steered).hasUntrustedSteering(dataRoot: dataRoot) else { return nil }
        return steered
    }

    static func noteTold(_ trials: [TrialTold], dataRoot: URL) {
        for trial in trials {
            do { try AbilityStore(dataRoot: dataRoot).changeTrial(id: trial.part, .told(version: trial.version, grounds: trial.grounds), turn: nil) }
            catch { nativeLog("EngineSleep: %@'s verdict could not be marked as given: %@", trial.part, error.localizedDescription) }
        }
    }
}
