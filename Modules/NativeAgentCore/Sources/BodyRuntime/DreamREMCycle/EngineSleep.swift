import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `EngineSleep.swift` | `EngineSleep`: evidence-based trial and candidate readings, measured costs and explicit source gaps |

public enum EngineSleep {
    static let decisionSpan: TimeInterval = 14 * 86_400
    static let keptSpan: TimeInterval = 28 * 86_400
    static let lineLimit = 280
    static let turnCountUnit = "settled_turn_union"
    static let turnBaselineEvidence = "complete_traces_and_corrections"

    enum TrialOutcome: Equatable {
        case judged(PartTrial.Verdict.Outcome)
        case waiting, superseded, unread

        var name: String {
            switch self {
            case .judged(let outcome): outcome.rawValue
            case .waiting: "waiting"
            case .superseded: "superseded"
            case .unread: "unread"
            }
        }
    }

    struct TrialFinding {
        let outcome: TrialOutcome
        let reading: NightTrial
        var grounds: String?
        var told: String?

        var part: String { reading.part }
        var version: String { reading.version }
        var news: Bool { grounds != nil && grounds != told }
    }

    struct TrialTold: Codable, Sendable {
        let part: String
        let version: String
        let grounds: String?
    }

    struct ClosedTrial {
        let part: String
        let verdict: AbilityStore.TrialVerdict

        var reading: JSONValue {
            .object(["part": .string(part), "verdict": .string(verdict.rawValue)])
        }
    }

    struct FaultFinding {
        let fault: Fault
        let peers: [String]
        let unasked: Bool

        var line: String {
            let input = fault.nextCall?.objectValue?["input"].flatMap { try? $0.serialize(pretty: false) }
            let next = (input.map { " Next: app " + $0 + "." } ?? "") + (fault.ability == nil ? "" : " Never repeat a write as proof.")
            let words = DreamPart.redact(fault.title + ": " + fault.words).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return TextClipping.prefixOrWhole(words, maxCharacters: max(80, EngineSleep.lineLimit - next.count)) + next
        }
    }

    struct Findings {
        var revision: Bool
        var faults: [FaultFinding] = []
        var trials: [TrialFinding] = []
        var candidates: [NightCandidate] = []
        var skipped: [String: Int] = [:]
        var gaps: [NightGap] = []
        var said: [String: String] = [:]
        var asked: [String] = []
        var comparisons: [PartTrial.Match] = []
        var lessons: [KnowHow.Proof] = []
        var asides: [String] = []
        var baselines: [(part: String, version: String, kept: PartTrial.Tally)] = []
    }

    static var revision: Bool {
        let defaults = UserDefaults.standard
        return NativeCognitionRuntime.innerLifeIsOn(defaults: defaults) && (defaults.object(forKey: "selfImprovementEnabled") == nil || defaults.bool(forKey: "selfImprovementEnabled"))
    }

    public static func read(dataRoot: URL, since: Date, through: Date) async throws -> NightReading {
        guard since < through else {
            throw ToolFailureError("The night's window must start before it ends.", argumentPath: "since",
                accepted: "An ISO time before now.", effects: .none)
        }
        let capture = await SurpriseReading.capture(dataRoot: dataRoot, since: since, through: through)
        let window = await capture.slice(dataRoot: dataRoot, since: since, through: through, checkLateCommits: false)
        let found = await Self.findings(dataRoot: dataRoot, since: since, through: through, window: window, capture: capture)
        return NightReading(since: since, through: through, found)
    }

    static func findings(
        dataRoot: URL, since: Date, through: Date, window: SurpriseReading, capture: SurpriseReading.Capture? = nil
    ) async -> Findings {
        var found = Findings(revision: Self.revision)
        noteGaps(window, "window", found: &found)
        let store = AbilityStore(dataRoot: dataRoot)
        let catalog: SleepCatalog
        do { catalog = try store.catalog() } catch {
            found.gaps.append(Self.gap("abilities", reason: error.localizedDescription))
            return found
        }
        let current = catalog.retained[.current] ?? [:]

        found = await readSleepTrials(
            found, dataRoot: dataRoot, since: since, through: through, window: window, store: store, catalog: catalog, current: current, capture: capture
        )
        guard found.revision else { return found }
        do { found.lessons = try await Self.unhelpful(dataRoot: dataRoot, since: since, through: through) }
        catch { found.gaps.append(Self.gap("lessons", reason: error.localizedDescription)) }
        do { found.asides = try await Self.alike(dataRoot: dataRoot, since: since, through: through) }
        catch { found.gaps.append(Self.gap("saved lessons", reason: error.localizedDescription)) }
        let (withGaps, considered, traced) = await sleepCandidateIDs(found, dataRoot: dataRoot, since: since, through: through,
            window: window, store: store, catalog: catalog, current: current)
        return await rankSleepCandidates(withGaps, dataRoot: dataRoot, since: since, through: through, window: window,
            store: store, catalog: catalog, current: current, considered: considered, traced: traced, capture: capture)
    }

    private typealias SleepCatalog = (files: [AbilityStore.File], retained: [AbilityStore.Slot: [String: AbilityStore.File]], states: [String: JSONValue])

    private static func noteGaps(_ reading: SurpriseReading, _ span: String, found: inout Findings) {
        for gap in reading.gaps {
            found.gaps.append(NightGap(source: gap.source, reading: span, unreadable: gap.unreadable))
        }
    }

    private static func readSleepTrials(
        _ initial: Findings,
        dataRoot: URL,
        since: Date,
        through: Date,
        window: SurpriseReading,
        store: AbilityStore,
        catalog: SleepCatalog,
        current: [String: AbilityStore.File],
        capture: SurpriseReading.Capture?
    ) async -> Findings {
        var found = initial
        for (id, value) in catalog.states.sorted(by: { $0.key < $1.key }) {
            let trial: AbilityStore.OpenTrial
            do {
                guard let checked = try AbilityStore.openTrial(id: id, row: value) else { continue }
                trial = checked
            } catch {
                found.gaps.append(Self.gap("trial", reason: error.localizedDescription, part: id))
                continue
            }
            let version = trial.version, keptKey = trial.kept
            var entry = NightTrial(part: id, verdict: TrialOutcome.unread.name, version: version, kept: keptKey, opened: trial.opened)
            func finding(_ outcome: TrialOutcome) -> TrialFinding {
                entry.verdict = outcome.name
                return TrialFinding(outcome: outcome, reading: entry, told: trial.told)
            }
            let versions = runs(id, catalog: catalog)
            if let file = current[id], store.identity(file) == version {
                entry.kind = file.kind.rawValue
                let tried: PartTrial.Tally, kept: PartTrial.Tally
                if file.kind == .turn {
                    let opened = trial.openedAt
                    guard opened < through, let at = keptKey.firstIndex(of: "@") else {
                        found.gaps.append(Self.gap("trial", reason: "The saved trial lacks its version, kept version or opening time.", part: id))
                        continue
                    }
                    let born = versions[keptKey]?.objectValue?["first_seen"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601)
                    let from = born.map { max($0, opened.addingTimeInterval(-Self.keptSpan)) }
                    let frozen = trial.keptTurns?.objectValue
                    let needsBefore = frozen == nil && from.map { $0 < opened } == true
                    let trialSince = needsBefore ? (from ?? opened) : opened
                    let trialCapture: SurpriseReading.Capture?
                    let trialCheckLate: Bool
                    if let capture, capture.covers(since: trialSince, through: through) {
                        trialCapture = capture
                        trialCheckLate = capture.unboundedUpper
                    } else if needsBefore {
                        trialCapture = await SurpriseReading.capture(dataRoot: dataRoot, since: trialSince, through: through)
                        trialCheckLate = false
                    } else {
                        trialCapture = capture
                        trialCheckLate = capture?.unboundedUpper ?? true
                    }
                    let sinceOpened = await SurpriseReading.read(
                        dataRoot: dataRoot, since: opened, through: through,
                        capture: trialCapture, checkLateCommits: trialCheckLate
                    )
                    noteGaps(sinceOpened, "trial", found: &found)
                    if trial.keptTurns != nil, frozen == nil {
                        found.gaps.append(Self.gap("trial_baseline", reason: "frozen_turn_evidence_unknown", part: id))
                        found.trials.append(finding(.unread))
                        continue
                    }
                    var before: SurpriseReading?
                    if frozen == nil, from == nil {
                        found.gaps.append(Self.gap("trial_baseline",
                            reason: "The kept version has no first_seen provenance.", part: id))
                        found.trials.append(finding(.unread))
                        continue
                    }
                    if frozen == nil, let from, from < opened {
                        let read = await SurpriseReading.read(
                            dataRoot: dataRoot, since: from, through: opened,
                            capture: trialCapture, checkLateCommits: trialCheckLate
                        )
                        noteGaps(read, "kept_record", found: &found)
                        before = read
                    }
                    guard !Self.unread(sinceOpened), !(before.map(Self.unread) ?? false) else {
                        found.trials.append(finding(.unread))
                        continue
                    }
                    tried = Self.turnTally(sinceOpened, .turnProgram(version))
                    if let frozen {
                        guard frozen["counting"] == .string(Self.turnCountUnit),
                              frozen["evidence"] == .string(Self.turnBaselineEvidence),
                              let uses = frozen["uses"]?.exactIntegerValue, uses >= 0,
                              let misses = frozen["target_misses"]?.exactIntegerValue, (0...uses).contains(misses),
                              let surprises = frozen["surprises"]?.exactIntegerValue, (misses...uses).contains(surprises),
                              let rounds = try? AbilityStore.roundHistogram(frozen["rounds"], at: "trial_baseline", uses: Int64(uses)) else {
                            found.gaps.append(Self.gap("trial_baseline", reason: "frozen_turn_evidence_unknown", part: id))
                            found.trials.append(finding(.unread))
                            continue
                        }
                        kept = PartTrial.Tally(uses: uses, targetMisses: misses, surprises: surprises, rounds: rounds)
                    } else {
                        kept = before.map { Self.turnTally($0, .turnProgram(String(keptKey[..<at]))) }
                            ?? PartTrial.Tally(uses: 0, targetMisses: 0, surprises: 0)
                        found.baselines.append((id, version, kept))
                    }
                } else {
                    do {
                        tried = try Self.partTally(versions[store.versionKey(file)], file: file)
                        let previous = catalog.retained[.previous]?[id]
                        kept = try Self.partTally(versions[keptKey], file: previous.flatMap { store.versionKey($0) == keptKey ? $0 : nil })
                    } catch {
                        found.gaps.append(Self.accountingGap(id, error))
                        found.trials.append(finding(.unread))
                        continue
                    }
                }
                let key = store.versionKey(file)
                let clear = !Self.unread(window) && !window.surprises.contains { surprise in
                    guard surprise.owner == .ability(id) else { return false }
                    return (surprise.versionKey(in: versions) ?? key) == key
                }
                let verdict = PartTrial.verdict(trial: tried, kept: kept, clearWindow: clear)
                entry.trialRecord = NightTally(tried)
                entry.keptRecord = NightTally(kept)
                entry.m0 = verdict.m0
                entry.target = verdict.target.map(NightBound.init)
                entry.surprise = verdict.surprise.map(NightBound.init)
                entry.cost = verdict.cost.map(NightBound.init)
                entry.effort = verdict.effort.map(NightEffort.init)
                entry.heals = verdict.heals
                found.said[id] = Self.said(id, verdict, tried: tried, kept: kept, backTo: (try? store.goesBack(id: id, trial: trial)) == true ? keptKey : nil)
                entry.missing = PartTrial.missing(trial: tried, kept: kept)
                var judged = finding(.judged(verdict.outcome))
                judged.grounds = verdict.grounds
                found.trials.append(judged)
            } else if let next = catalog.retained[.next]?[id], store.identity(next) == version {
                found.trials.append(finding(.waiting))
            } else {
                found.trials.append(finding(.superseded))
            }
        }
        return found
    }

    private static func runs(_ id: String, catalog: SleepCatalog) -> [String: JSONValue] {
        catalog.states[id]?.objectValue?["runs"]?.objectValue?["versions"]?.objectValue ?? [:]
    }

    private static func sleepCandidateIDs(_ initial: Findings, dataRoot: URL, since: Date, through: Date, window: SurpriseReading,
                                           store: AbilityStore, catalog: SleepCatalog, current: [String: AbilityStore.File]) async
        -> (Findings, considered: Set<String>, traced: Bool) {
        var found = initial, ailing = Set<String>()
        let ill = await Faults.now(dataRoot)
        for (owner, why) in ill.unread.sorted(by: { $0.key < $1.key }) { found.gaps.append(Self.gap("faults", reason: owner + ": " + why)) }
        for fault in ill.faults {
            if let part = fault.ability { ailing.insert(part) }
            guard !fault.isForUser, let peers = Self.steering(fault, dataRoot: dataRoot) else { continue }
            found.faults.append(.init(fault: fault, peers: peers, unasked: fault.since.map { $0 >= since && $0 < through } ?? false))
        }

        var considered = Set<String>()
        for (id, file) in current where file.kind != .turn {
            do {
                let evidence = runs(id, catalog: catalog)[store.versionKey(file)]
                let recent = try Self.hours(evidence, from: since, to: through, file: file)
                if file.kind == .part, let prior = catalog.retained[.previous]?[id], store.versionKey(prior) != store.versionKey(file) {
                    let kept = try partTally(runs(id, catalog: catalog)[store.versionKey(prior)], file: prior)
                    found.comparisons += PartTrial.matches(trial: recent.record, kept: kept).filter {
                        guard $0.stopped, let first = $0.first else { return false }
                        return first > since && first <= through
                    }
                }
                if recent.misses > 0 || (recent.uses > 0 && PartTrial.effortCandidate(kept: recent.record) != nil) {
                    considered.insert(id)
                }
            } catch { found.gaps.append(Self.accountingGap(id, error)) }
        }
        found.comparisons.sort { $0.line < $1.line }
        let traced = !Self.unread(window)
        if let turn = current.values.first(where: { $0.kind == .turn }), window.misses(.turnProgram(store.identity(turn))) > 0 {
            considered.insert(turn.id)
        }
        return (found, considered.subtracting(ailing), traced)
    }

    private static func rankSleepCandidates(_ initial: Findings, dataRoot: URL, since: Date, through: Date, window: SurpriseReading,
                                              store: AbilityStore, catalog: SleepCatalog, current: [String: AbilityStore.File],
                                              considered: Set<String>, traced: Bool,
                                              capture: SurpriseReading.Capture?) async -> Findings {
        var found = initial
        var candidates: [(rounds: Double?, value: NightCandidate, line: String)] = []
        var span: SurpriseReading?
        for id in considered.sorted() {
            do {
                if try AbilityStore.openTrial(id: id, row: catalog.states[id]) != nil { found.skipped["open_trial", default: 0] += 1; continue }
                guard let file = current[id] else { found.skipped["gone", default: 0] += 1; continue }
                let versions = runs(id, catalog: catalog)
                let key = store.versionKey(file), evidence = versions[key]
                let record: PartTrial.Tally
                let owner: SurpriseReading.Owner = file.kind == .turn ? .turnProgram(store.identity(file)) : .ability(id)
                let uses: Int, misses: Int, expected: Int
                let rest: (uses: Int, misses: Int)
                func candidate(_ reason: String, uses: Int, misses: Int, mean: Double?) -> NightCandidate {
                    var row = NightCandidate(part: id, reason: reason, kind: file.kind.rawValue, version: key, uses: uses, misses: misses, meanRounds: mean)
                    if traced {
                        row.corrected = file.kind == .turn ? window.count(owner, kind: "corrected") : window.surprises.filter {
                            $0.owner == owner && $0.kind == "corrected" && $0.versionKey(in: versions) == key
                        }.count
                    }
                    return row
                }
                if file.kind == .turn {
                    record = try Self.partTally(evidence)
                    guard traced else { found.skipped["unread", default: 0] += 1; continue }
                    guard let born = evidence?.objectValue?["first_seen"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else {
                        found.gaps.append(Self.gap("turn_provenance", reason: "The turn version has no first_seen provenance.", part: id))
                        continue
                    }
                    let decisionStart = through.addingTimeInterval(-Self.decisionSpan)
                    let candidateSince = min(born, decisionStart)
                    let candidateCapture: SurpriseReading.Capture
                    let candidateCheckLate: Bool
                    if let capture, capture.covers(since: candidateSince, through: through) {
                        candidateCapture = capture
                        candidateCheckLate = capture.unboundedUpper
                    } else {
                        candidateCapture = await SurpriseReading.capture(dataRoot: dataRoot, since: candidateSince, through: through)
                        candidateCheckLate = false
                    }
                    let life = await SurpriseReading.read(
                        dataRoot: dataRoot, since: born, through: since,
                        capture: candidateCapture, checkLateCommits: candidateCheckLate
                    )
                    noteGaps(life, "turn_program_record", found: &found)
                    guard !Self.unread(life) else { found.skipped["unread", default: 0] += 1; continue }
                    if span == nil {
                        let read = await SurpriseReading.read(
                            dataRoot: dataRoot, since: decisionStart, through: through,
                            capture: candidateCapture, checkLateCommits: candidateCheckLate
                        )
                        noteGaps(read, "decision_span", found: &found)
                        span = read
                    }
                    guard let decision = span, !Self.unread(decision) else { found.skipped["unread", default: 0] += 1; continue }
                    (uses, misses, expected) = (window.uses[owner] ?? 0, window.misses(owner), decision.uses[owner] ?? 0)
                    rest = (life.uses[owner] ?? 0, life.misses(owner))
                } else {
                    let recent = try Self.hours(evidence, from: since, to: through, file: file)
                    (uses, misses, record) = (recent.uses, recent.misses, recent.record)
                    rest = (record.uses - uses, record.targetMisses - misses)
                    let from = through.addingTimeInterval(-Self.decisionSpan)
                    let recentUses = try Self.hours(evidence, from: from, to: through).uses
                    if let (measured, needed, mean, completed) = PartTrial.effortCandidate(kept: record) {
                        let turnsPerRun = Double(measured) / Double(record.uses)
                        let expectedTurns = (Double(recentUses) * turnsPerRun).rounded(.down)
                        guard expectedTurns >= Double(needed) else { found.skipped["undecidable", default: 0] += 1; continue }
                        var effort = candidate("effort", uses: uses, misses: misses, mean: mean)
                        effort.measuredTurns = measured
                        effort.expectedTurns = expectedTurns
                        effort.neededTurns = needed
                        let line = "\(id) completed one input \(completed) times, averaging "
                            + (unsafe "\(String(format: "%.2f", mean)) tool rounds per turn in \(measured) measured turns. Could it take fewer? ")
                            + "A comparison needs at least \(needed) trial turns."
                        candidates.append((Double(uses) * turnsPerRun * (mean - 1), effort, line))
                        continue
                    }
                    let previous = try catalog.retained[.previous]?[id].map { try Self.hours(versions[store.versionKey($0)], from: from, to: through).uses }
                    expected = try Self.countSum(recentUses, previous ?? 0)
                }
                guard rest.uses > 0 else { found.skipped["no_baseline", default: 0] += 1; continue }
                let longRun = Double(rest.misses) / Double(rest.uses)
                guard PartTrial.rose(uses: uses, misses: misses, longRun: longRun) else { continue }
                let total = file.kind == .turn
                    ? (uses: try Self.countSum(rest.uses, uses), misses: try Self.countSum(rest.misses, misses))
                    : (uses: record.uses, misses: record.targetMisses)
                guard total.uses > 0, let needed = PartTrial.needed(m0: Double(total.misses) / Double(total.uses)), expected >= needed else {
                    found.skipped["undecidable", default: 0] += 1; continue
                }
                let rounds = record.meanRounds.map { Double(misses) * $0 }
                var surprise = candidate("surprise", uses: uses, misses: misses, mean: record.meanRounds)
                surprise.lower = Expectation.lowerBound(hits: misses, tries: uses)
                surprise.expectedUses = expected
                surprise.neededUses = needed
                surprise.longRun = longRun
                let spent = record.meanRounds.map { unsafe "it averages " + String(format: "%.1f", $0) + " tool rounds per recorded turn that used it" }
                    ?? "its tool rounds per recorded turn are unmeasured"
                let line = "\(id) surprised more than its record: \(misses) of \(uses) uses missed in this window against a long-run "
                    + "\(Self.percent(longRun)) miss rate; \(spent); "
                    + "\(expected) uses expected within 14 days, \(needed) needed to decide a trial."
                candidates.append((rounds, surprise, line))
            } catch { found.gaps.append(Self.accountingGap(id, error)) }
        }
        candidates.sort { left, right in
            switch (left.rounds, right.rounds) {
            case let (lhs?, rhs?) where lhs != rhs: return lhs > rhs
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.value.part < right.value.part
            }
        }
        found.candidates = candidates.map(\.value)
        found.asked = candidates.map(\.line)
        return found
    }

    static func turnTally(_ reading: SurpriseReading, _ owner: SurpriseReading.Owner) -> PartTrial.Tally {
        let misses = reading.misses(owner)
        return PartTrial.Tally(uses: reading.uses[owner] ?? 0, targetMisses: misses, surprises: reading.surprisedUses(owner),
                               rounds: reading.turnRounds[owner] ?? [:], heals: reading.count(owner, kind: "healed"))
    }

    static func said(_ id: String, _ verdict: PartTrial.Verdict, tried: PartTrial.Tally, kept: PartTrial.Tally,
                     backTo keptKey: String?) -> String? {
        switch verdict.outcome {
        case .kept:
            return "Kept \(id). \(tried.uses - tried.targetMisses) completed, \(tried.targetMisses) missed, \(tried.refused) refused. "
                + "Prior misses \(kept.targetMisses)/\(kept.uses)."
        case .setAside:
            var worse: [String] = []
            if verdict.surprise?.clears == true {
                worse.append("\(tried.surprises) surprises in \(tried.uses) uses against the kept self's \(kept.surprises) in \(kept.uses)")
            }
            if verdict.cost?.clears == true { worse.append("more of its uses ran past the kept self's mean rounds") }
            if verdict.heals > 0 { worse.append("\(verdict.heals) heals away from it") }
            return "Your trial of \(id) is confidently worse. " + (keptKey.map { "To go back to version \($0.prefix(12)): ability.save {id:\"\(id)\", set_aside:true, why}. " }
                ?? "The version it came from is no longer held; ability.save {id:\"\(id)\", edits} mends this one. ")
                + worse.joined(separator: "; ") + "."
        case .open:
            guard let effort = verdict.effort, effort.fewerRounds else { return nil }
            let mean = effort.trialMean, prior = effort.keptMean
            return (unsafe "\(id) took fewer rounds per turn on input \(effort.digest.prefix(8)), averaging \(String(format: "%.2f", mean)) over ")
                + (unsafe "\(effort.trialTurns) turns, down from \(String(format: "%.2f", prior)) over \(effort.keptTurns). The trial stays open for your judgment.")
        }
    }

    static func lines(_ found: Findings, closed: [ClosedTrial]) -> [String] {
        var lines = found.faults.filter(\.unasked).map(\.line)
        for trial in closed {
            let part = trial.part
            switch trial.verdict {
            case .kept: if let line = found.said[part] { lines.append(line) }
            case .setAside: lines.append("Closed the trial of \(part) as set aside: the kept self saved forward is its current version.")
            case .superseded: lines.append("Closed the trial of \(part) as superseded: its version under trial is no longer current or waiting.")
            }
        }
        lines += found.trials.filter(\.news).compactMap { found.said[$0.part] }
        if let match = found.comparisons.first { lines.append(match.brief) }
        lines += found.asked + found.lessons.map(Self.line) + found.asides
        var sources: [String] = []
        for gap in found.gaps where !sources.contains(gap.source) { sources.append(gap.source) }
        if !sources.isEmpty { lines.append("Unread tonight: " + sources.joined(separator: ", ") + "; what they hold is unknown, not zero.") }
        return lines.map { $0.count <= Self.lineLimit ? $0 : String($0.prefix(Self.lineLimit - 1)) + "…" }
    }

    static func percent(_ rate: Double) -> String { String(Int((rate * 100).rounded())) + "%" }

    static func folded(_ folded: [String: [String: Int]]) -> JSONValue {
        var parts: [String: JSONValue] = [:]
        for (part, counts) in folded {
            var fields: [String: JSONValue] = ["corrected": .int(Int64(counts["corrected"] ?? 0)), "slog": .int(Int64(counts["slog"] ?? 0))]
            if let unattributed = counts["unattributed"] { fields["unattributed"] = .int(Int64(unattributed)) }
            parts[part] = .object(fields)
        }
        return .object(parts)
    }

    static func night(
        _ found: Findings,
        since: Date,
        through: Date,
        closed: [ClosedTrial],
        folded: [String: [String: Int]],
        attend: Bool
    ) -> JSONValue {
        var fields: [String: JSONValue]
        do { fields = try NightReading(since: since, through: through, found).fields() }
        catch { fields = ["detail": .string("The night's reading could not be written: " + error.localizedDescription)] }
        fields["attend"] = .bool(attend)
        fields["lines"] = .array(Self.lines(found, closed: closed).map(JSONValue.string))
        fields["closed"] = .array(closed.map(\.reading))
        fields["folded"] = Self.folded(folded)
        let unasked = found.faults.filter(\.unasked)
        if !unasked.isEmpty { fields["fault_peers"] = .array(Set(unasked.flatMap(\.peers)).sorted().map(JSONValue.string)) }
        let told = found.trials.filter(\.news).map { TrialTold(part: $0.part, version: $0.version, grounds: $0.grounds) }
        if !told.isEmpty { fields["trials_told"] = try? JSONValue.fromEncodable(told) }
        return .object(fields)
    }

    static func completedHour(_ at: Date) -> Date {
        Date(timeIntervalSince1970: floor(at.timeIntervalSince1970 / 3_600) * 3_600)
    }

    static func gap(_ source: String, reason: String, part: String? = nil) -> NightGap {
        NightGap(source: source, reason: reason, part: part)
    }

    static func accountingGap(_ part: String, _ error: Error) -> NightGap {
        gap("part_accounting", reason: error.localizedDescription, part: part)
    }

    static func partTally(_ evidence: JSONValue?, file: AbilityStore.File? = nil) throws -> PartTrial.Tally {
        let tally = PartTrial.Tally(record: evidence, file: file)
        if let gap = tally.accountingGap { throw accountingFailure(gap) }
        return tally
    }

    static func accountingFailure(_ words: String) -> ToolFailureError {
        ToolFailureError(words, effects: .none, code: "part_accounting_gap",
            instruction: "Read the named version's accounting and repair its cause without replacing the saved evidence.", recovery: .repair)
    }

    static func countSum(_ lhs: Int, _ rhs: Int) throws -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw accountingFailure("Accounting count overflow.") }
        return sum
    }

    static func hours(_ evidence: JSONValue?, from: Date, to: Date, file: AbilityStore.File? = nil) throws -> (uses: Int, misses: Int, record: PartTrial.Tally) {
        let record = try partTally(evidence, file: file)
        let from = completedHour(from), to = completedHour(to)
        var total = (uses: 0, misses: 0)
        for (hour, bucket) in evidence?.objectValue?["hours"]?.objectValue ?? [:] {
            guard let start = NativeTimestampFormat.parseISO8601(hour + ":00:00Z"), let counts = bucket.objectValue else {
                throw accountingFailure("Unreadable accounting hour.")
            }
            guard start >= from, start < to else { continue }
            for (outcome, value) in counts where AbilityStore.trialOutcomes.contains(outcome) {
                guard let n = value.exactIntegerValue, n >= 0 else { throw accountingFailure("Unreadable hourly count.") }
                total.uses = try countSum(total.uses, n)
                if ["error", "cut"].contains(outcome) { total.misses = try countSum(total.misses, n) }
            }
        }
        return (total.uses, total.misses, record)
    }

    static func unread(_ reading: SurpriseReading) -> Bool {
        reading.gaps.contains { $0.source == "turn_traces" || $0.source == "correction_ledger" }
    }

    static func tally(_ tally: PartTrial.Tally, counting: String, evidence: String) -> JSONValue {
        .object(["uses": .int(Int64(tally.uses)), "target_misses": .int(Int64(tally.targetMisses)),
            "surprises": .int(Int64(tally.surprises)), "mean_rounds": tally.meanRounds.map(JSONValue.double) ?? .null,
            "counting": .string(counting), "evidence": .string(evidence),
            "rounds": .object(Dictionary(uniqueKeysWithValues: tally.rounds.map { (String($0.key), .int(Int64($0.value))) }))])
    }

    static func silent(_ found: Findings) -> Bool {
        found.gaps.isEmpty && found.comparisons.isEmpty && !found.faults.contains(where: \.unasked) && found.candidates.isEmpty && found.lessons.isEmpty && found.asides.isEmpty
            && found.trials.allSatisfy { !$0.news && [TrialOutcome.judged(.open), .judged(.setAside), .waiting].contains($0.outcome) }
    }
}
