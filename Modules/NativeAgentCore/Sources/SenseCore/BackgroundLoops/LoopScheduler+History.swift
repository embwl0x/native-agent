import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopScheduler+History.swift` | LoopScheduler durable run/completion history, first-seen stamps, organ pulses and ordered checkpoints |

extension LoopScheduler {
    struct BeatSample: Sendable {
        let id: String?
        let pulse: OrganPulse
    }

    internal func loadPersistedStateIfNeeded() async {
        if persistedStateLoaded { return }
        let load: Task<PersistedLoopState, Never>
        if let inFlight = persistedStateLoad {
            load = inFlight
        } else {
            let path = loopStatePath
            load = Task { await Self.readLoopState(path) }
            persistedStateLoad = load
        }
        let loaded = await load.value
        guard !persistedStateLoaded else { return }
        persistedStateLoaded = true
        persistedStateLoad = nil
        for (id, date) in loaded.runs where persistedLastRun[id] == nil {
            persistedLastRun[id] = date
        }
        for (id, date) in loaded.completions where persistedLastCompleted[id] == nil {
            persistedLastCompleted[id] = date
        }
        for (id, date) in loaded.firstSeen {
            persistedFirstSeen[id] = [persistedFirstSeen[id], date].compactMap { $0 }.min()
        }
        if let fault = loaded.fault {
            persistedStateFault = fault
            await appendFailureReceipt(loopId: Self.loopStateReceiptId,
                error: fault + "; every loop's timing restarted from this launch")
        }
    }


    package static func readLoopState(
        _ path: URL
    ) async -> PersistedLoopState {
        let value: JSONValue
        do {
            value = try await DurableFiles.readJSON(path, ifMissing: .object([:]))
        } catch {
            nativeLog("BackgroundLoops: loop state unreadable, starting with no run history: %@", "\(error)")
            return ([:], [:], [:], "Loop run history unreadable: \(error.localizedDescription)")
        }
        return decodeLoopState(value)
    }

    package static func decodeLoopState(_ value: JSONValue) -> PersistedLoopState {
        guard case .object(let root) = value else {
            return ([:], [:], [:], "Loop run history is not a JSON object")
        }
        var damaged: [String] = []
        func stamps(_ key: String) -> [String: Date] {
            guard let section = root[key] else { return [:] }
            guard case .object(let rows) = section else { damaged.append(key); return [:] }
            var result: [String: Date] = [:]
            for (id, raw) in rows {
                guard case .string(let stamp) = raw, let date = NativeTimestampFormat.parsePlainISO8601(stamp) else {
                    damaged.append("\(key).\(id)")
                    continue
                }
                result[id] = date
            }
            return result
        }
        let runs = stamps("loops"), completions = stamps("completions"), firstSeen = stamps("firstSeen")
        return (runs, completions, firstSeen,
                damaged.isEmpty ? nil : "Loop run history has unreadable entries: " + damaged.sorted().joined(separator: ", "))
    }

    private static func decodeBeat(_ detail: ExperienceStore.Detail) throws -> OrganPulse {
        guard detail.subject.hasPrefix("organ:"), detail.subject.count > "organ:".count,
              case .object(let row) = try JSONValue.parse(detail.row),
              case .string(let word)? = row["outcome"], let outcome = OrganPulse.Outcome(rawValue: word),
              case .string(let note)? = row["note"]
        else { throw PersistenceCoreError.ioFailure("Organ beat detail \(detail.seq) is unreadable") }
        let counted = row["yield"], clocked = row["cadence"]
        let count = counted?.exactIntegerValue, seconds = clocked?.numberValue(coercingStrings: false, finiteOnly: true)
        guard counted == nil || count != nil, clocked == nil || seconds != nil else {
            throw PersistenceCoreError.ioFailure("Organ beat detail \(detail.seq) has unreadable yield or cadence")
        }
        let legacyOff = "off: "
        let wasOff = detail.once == nil && outcome == .held && note.hasPrefix(legacyOff)
        let progress = try row["progress"].map {
            try JSONDecoder().decode(OrganPulse.Progress.self, from: $0.serializedData(pretty: false))
        }
        return OrganPulse(organ: String(detail.subject.dropFirst("organ:".count)), at: detail.at,
                          outcome: wasOff ? .off : outcome, note: wasOff ? String(note.dropFirst(legacyOff.count)) : note,
                          yield: count, cadence: seconds, progress: progress)
    }

    internal func flushLoopState() async {
        lastDurableFlushAt = Date()
        let snapshot = JSONValue.object([
            "version": .string("1"),
            "loops": .object(persistedLastRun.mapValues { .string(NativeTimestampFormat.plainZulu($0)) }),
            "completions": .object(persistedLastCompleted.mapValues { .string(NativeTimestampFormat.plainZulu($0)) }),
            "firstSeen": .object(persistedFirstSeen.mapValues { .string(NativeTimestampFormat.plainZulu($0)) }),
        ])
        let previous = persistedStateWrite
        let write = Task {
            await previous?.value
            do {
                let stored = try await DurableFiles.readJSON(loopStatePath, ifMissing: .null)
                if stored != snapshot {
                    try await DurableFiles.writeJSON(snapshot, to: loopStatePath)
                }
                consecutiveFailures[Self.loopStateReceiptId] = 0
            } catch {
                lastDurableFlushAt = nil
                FileHandle.standardError.write(Data(
                    "BackgroundLoops: failed to persist loop run state: \(error)\n".utf8
                ))
                await appendFailureReceipt(loopId: Self.loopStateReceiptId,
                    error: "Loop run history could not be saved: \(error.localizedDescription)")
                consecutiveFailures[Self.loopStateReceiptId, default: 0] += 1
            }
        }
        persistedStateWrite = write
        await write.value
    }

    internal func recordDurableRun(loopId: String, at date: Date) async {
        persistedLastRun[loopId] = date
        await flushLoopState(cadence: loops[loopId]?.loop.wake.period, at: Date())
    }

    private func flushLoopState(cadence: TimeInterval?, at date: Date) async {
        if let cadence, cadence < durableFlushImmediateInterval,
           let lastDurableFlushAt,
           date.timeIntervalSince(lastDurableFlushAt) < durableFlushImmediateInterval {
            return
        }
        await flushLoopState()
    }

    func recordPulse(_ pulse: OrganPulse) async {
        let id = "organ.beat:" + UUID().uuidString
        let detail: ExperienceStore.Detail
        do {
            var row: [String: JSONValue] = ["outcome": .string(pulse.outcome.rawValue), "note": .string(pulse.note)]
            row["yield"] = pulse.yield.map { .int(Int64($0)) }
            row["cadence"] = pulse.cadence.map(JSONValue.double)
            if let progress = pulse.progress { row["progress"] = try .fromEncodable(progress) }
            detail = .init(source: "body", at: pulse.at, subject: "organ:" + pulse.organ, kind: "beat",
                           row: try JSONValue.object(row).serializedData(pretty: false), once: id)
        } catch {
            nativeLog("BackgroundLoops: organ beat could not be encoded: %@", error.localizedDescription)
            return
        }
        beatReading.rings[pulse.organ] = Self.ring(beatReading.rings[pulse.organ] ?? [], adding: BeatSample(id: id, pulse: pulse))
        if let last = recordedBeats[pulse.organ], last.row == detail.row, (0..<3_600).contains(pulse.at.timeIntervalSince(last.at)) { return }
        recordedBeats[pulse.organ] = detail
        pendingBeats.append(detail)
        if beatWrite == nil {
            beatWrite = Task {
                await Task.yield()
                while !pendingBeats.isEmpty {
                    let batch = pendingBeats
                    pendingBeats = []
                    for detail in batch {
                        do {
                            try await ExperienceStore.at(dataRoot).note([detail])
                        } catch {
                            nativeLog("BackgroundLoops: organ beat could not be recorded: %@", error.localizedDescription)
                        }
                    }
                }
                beatWrite = nil
            }
        }
        await beatWrite?.value
    }

    private static func ring(_ ring: [BeatSample], adding beat: BeatSample) -> [BeatSample] {
        var ring = ring
        ring.insert(beat, at: ring.lastIndex { $0.pulse.at <= beat.pulse.at }.map { $0 + 1 } ?? 0)
        return Array(ring.suffix(OrganRecord.capacity))
    }

    func organRecords() async throws -> (records: [OrganRecord], unreadable: [String: String]) {
        if !beatReading.loaded {
            let details = try await ExperienceStore.at(dataRoot).details(.init(sources: ["body"], kinds: ["beat"]))
            if !beatReading.loaded {
                let live = beatReading.rings
                let liveIDs = Set(live.values.flatMap { $0.compactMap(\.id) })
                var recordedLiveIDs: Set<String> = []
                var restored: [String: [BeatSample]] = [:]
                for detail in details {
                    do {
                        let pulse = try Self.decodeBeat(detail)
                        if let id = detail.once, liveIDs.contains(id) { recordedLiveIDs.insert(id) }
                        restored[pulse.organ] = Self.ring(restored[pulse.organ] ?? [], adding: BeatSample(id: detail.once, pulse: pulse))
                    } catch {
                        let organ = detail.subject.hasPrefix("organ:") ? String(detail.subject.dropFirst("organ:".count)) : detail.subject
                        beatReading.unreadable[organ] = (detail.at, error.localizedDescription)
                    }
                }
                for (organ, samples) in live {
                    for sample in samples where sample.id.map(recordedLiveIDs.contains) != true {
                        restored[organ] = Self.ring(restored[organ] ?? [], adding: sample)
                    }
                }
                beatReading.rings = restored
                beatReading.loaded = true
            }
        }
        let cutoff = Date().addingTimeInterval(-ExperienceStore.detailHorizon)
        beatReading.rings = beatReading.rings.mapValues { $0.filter { $0.pulse.at >= cutoff } }
        beatReading.unreadable = beatReading.unreadable.filter { $0.value.at >= cutoff }
        let reading = beatReading
        return (reading.rings.compactMap { OrganRecord(organ: $0.key, beats: $0.value.map(\.pulse)) }, reading.unreadable.mapValues { $0.why })
    }


}
