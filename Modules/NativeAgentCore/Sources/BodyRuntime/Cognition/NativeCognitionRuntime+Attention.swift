import Foundation
import SenseCore
import MindCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `NativeCognitionRuntime+Attention.swift` | Admit committed attention, serialize weighing, ignite thoughts and settle sleep |

extension NativeCognitionRuntime: AttentionIntake {
    private static let hourAppetiteMaximumLift = 0.15

    public func installStream(_ stream: any AttentionStream) async {
        guard !isAdmissionClosed else { return }
        attention.stream = stream
        guard !attention.opened, !attention.opening else { return }
        attention.opening = true
        defer { attention.opening = false }
        await matchCommittedCausalHappenings()
        guard !isAdmissionClosed else { return }
        var owed: [Experience]
        do { owed = try await Attention.owed(dataRoot: dataRoot) }
        catch { attentionFailed("opening", subject: "owed", error: error); return }
        guard !isAdmissionClosed else { return }
        attentionSucceeded("opening", subject: "owed")
        let read = Set(owed.map(\.id))
        owed += attention.openingHappenings.values.filter { !read.contains($0.id) }
        attention.openingHappenings.removeAll()
        attention.opened = true
        // Held answers no turn has taken in are the agent's news: read from their records whenever attention opens or wakes.
        HeldSends.publish(dataRoot: dataRoot)
        open(owed)
        await igniteReady(mode: "awake")
        await weighWaiting(mode: "awake")
    }

    private func matchCommittedCausalHappenings() async {
        do {
            let items = try await SwiftNativeDeskStore(dataRoot: dataRoot).liveState().items
            let at = now()
            let waits = items.compactMap(MyQueue.causalEntry).compactMap { entry -> (kind: Happening.Kind, subject: String, since: String)? in
                guard !MyQueue.isOver(entry, at: at), let wait = entry.step.causalWait,
                      case let .happening(kind, subject) = wait.trigger, let since = DeskClock.parseISO(wait.since) else { return nil }
                return (kind, subject, NativeTimestampFormat.fractionalZulu(since))
            }
            let committed = try await ExperienceStore.at(dataRoot).committedHappenings(matching: waits)
            for experience in committed where !MyQueue.isCausalMoment(experience.happening) {
                guard !isAdmissionClosed, !Task.isCancelled else { return }
                await releaseCausalMoments(.happening(experience))
            }
        } catch {
            attentionFailed("opening", subject: "declared happenings", error: error)
        }
    }

    public func took(_ experience: Experience) async {
        guard !isAdmissionClosed, let happening = experience.happening else { return }
        if !MyQueue.isCausalMoment(happening) { await releaseCausalMoments(.happening(experience)) }
        if happening.signal == "person.away", happening.door == "presence" { await senseHour(experience) }
        guard !isAdmissionClosed else { return }
        // A world line releases the agent's `on_news` steps it touches: those are moments the agent set, owed even through sleep or before opening.
        if happening.kind == .world { await releaseNewsIntentions(touchedBy: happening.words, watch: happening.door) }
        guard !isAdmissionClosed else { return }
        if !attention.opened {
            if happening.owed { attention.openingHappenings[experience.id] = experience }
            if !attention.opening, let stream = attention.stream { await installStream(stream) }
            return
        }
        if happening.owed {
            if attention.asleep { await woke("something owed arrived") }
            guard !isAdmissionClosed else { return }
            open([experience])
            return
        }
        if attention.asleep {
            // The user's arrival wakes the agent; everything else nobody asked about waits unweighed.
            if happening.signal == "person.here" { await woke("the user arrived") }
            return
        }
        await weigh([experience], mode: "awake")
    }

    public func arrived() async {
        guard !isAdmissionClosed else { return }
        if attention.asleep { await woke("a message arrived") }
    }

    private func handoff(_ work: @escaping @Sendable () async -> Void) {
        let id = UUID()
        attention.handoffs[id] = Task.detached { [weak self] in
            await work()
            await self?.retireHandoff(id)
        }
    }

    private func retireHandoff(_ id: UUID) {
        attention.handoffs[id] = nil
    }

    func drainAttentionAdmission() async -> Bool {
        guard await enterAttention() else { return false }
        defer { leaveAttention() }
        return await finishAttention()
    }

    func joinHandoffs() async {
        while !attention.handoffs.isEmpty {
            let pending = Array(attention.handoffs.values)
            for task in pending { await task.value }
        }
    }

    func open(_ owed: [Experience]) {
        guard !isAdmissionClosed, let stream = attention.stream else { return }
        var routes: [String: [Experience]] = [:]
        var mine: [Experience] = []
        for experience in owed {
            if MyQueue.isCausalMoment(experience.happening) {
                let attended = Attended(node: nil, drive: nil, happenings: [experience], readings: nil, mode: attention.asleep ? "waking" : "awake")
                handoff { await stream.think(attended) }
                continue
            }
            if experience.happening?.subject == "night", experience.happening?.door == "sense:night" {
                let attended = Attended(node: nil, drive: nil, happenings: [experience], readings: nil, mode: "night")
                handoff { await stream.rest(attended) }
                continue
            }
            if let route = experience.happening?.route, route != Attention.stream { routes[route, default: []].append(experience) }
            else { mine.append(experience) }
        }
        for (session, happenings) in routes { handoff { await stream.returnTo(session, happenings) } }
        guard !mine.isEmpty else { return }
        let attended = Attended(node: nil, drive: nil, happenings: mine, readings: nil, mode: attention.asleep ? "waking" : "awake")
        handoff { await stream.think(attended) }
    }

    func reofferQueueMoments() async {
        guard attention.opened, !isAdmissionClosed else { return }
        do {
            let owed = try await Attention.owed(dataRoot: dataRoot).filter {
                $0.happening?.kind == .moment && $0.happening?.subject.hasPrefix("queue:") == true && !MyQueue.isCausalMoment($0.happening)
            }
            guard !isAdmissionClosed else { return }
            attentionSucceeded("queue", subject: "owed")
            open(owed)
        } catch { attentionFailed("queue", subject: "owed", error: error) }
    }


    /// Each happening nobody asked about is weighed by the agent's turn program with what it feels and its worth lands where it means. Once the batch
    /// has landed, each node at one ignites once: a backlog gathers before it is thought about. A program without `weigh`, or one whose `weigh` fails,
    /// leaves the rest waiting unweighed and tells the agent once.
    func weigh(_ experiences: [Experience], mode: String) async {
        guard !isAdmissionClosed else { return }
        let epoch = await substrate.forgettingEpochs().mind
        guard await enterAttention() else { return }
        defer { leaveAttention() }
        guard !isAdmissionClosed, await finishAttention(), backgroundThinkingEnabled, !attention.asleep, let stream = attention.stream else { return }
        let feltAt = now()
        var weighed: [(experience: Experience, happening: Happening, care: UUID?, worth: Double, felt: JSONValue, said: JSONValue?, hour: HourOpportunity?)] = []
        weighing: for experience in experiences {
            guard !isAdmissionClosed else { return }
            guard let happening = experience.happening, !happening.owed else { continue }
            // Two passes may read the same waiting list: a happening already weighed is never weighed twice.
            do {
                let alreadyWeighed = try await Attention.weighed(experience.id, dataRoot: dataRoot)
                attentionSucceeded("weighed", subject: experience.id)
                if alreadyWeighed { continue }
            }
            catch { attentionFailed("weighed", subject: experience.id, error: error); continue }
            var care: UUID?
            let touch: CareTouchReading
            if happening.subject == "night", happening.door == "sense:night" {
                touch = .none
            } else if happening.kind == .self {
                if let selected = happening.care {
                    guard let id = UUID(uuidString: selected) else {
                        attentionFailed("care", subject: experience.id,
                            error: PersistenceCoreError.ioFailure("Invalid selected care identity: " + selected))
                        continue
                    }
                    care = id
                }
                touch = .none
            } else {
                touch = await substrate.careTouch(by: happening.words)
                // A watch's news is about what the watch watches: the touch says what it is worth, and it gathers on its own subject.
                if case .touches(let touched, _, _, _, _) = touch, !happening.watchNews { care = touched.id }
            }
            let felt: JSONValue
            let given: JSONValue
            var hourOpportunityRead: HourOpportunity?
            do {
                let node = try await substrate.attentionNode(care: care, subject: happening.subject, words: happening.words)
                let feeling = try await feltReading(touch: touch, node: node.key, door: happening.door, mode: mode, at: feltAt)
                guard var reading = feeling.objectValue else { throw CocoaError(.coderReadCorrupt) }
                if happening.subject == "night", happening.door == "sense:night" {
                    guard let shows = happening.shows else { throw PersistenceCoreError.ioFailure("The night line has no rest facts.") }
                    reading["rest"] = try JSONValue.parse(Data(shows.utf8))
                }
                if happening.subject == "hour", happening.door == "sense:hour" {
                    guard let shows = happening.shows,
                          case .object(let hour) = try JSONValue.parse(Data(shows.utf8)),
                          let rest = hour["rest"], let curiosity = hour["curiosity"] else {
                        throw PersistenceCoreError.ioFailure("The hour line has no rest or curiosity facts.")
                    }
                    reading["rest"] = rest
                    reading["curiosity"] = curiosity
                    reading["epistemicAppetite"] = .string("unavailable")
                    if let base = curiosity.numberValue(coercingStrings: false, finiteOnly: true) {
                        let opportunity = try await hourOpportunity()
                        hourOpportunityRead = opportunity
                        if let appetite = try await substrate.hourAppetite(meeting: opportunity.encounter, at: feltAt) {
                            let lift = Self.hourAppetiteMaximumLift * appetite.unfamiliarity * appetite.closureRate
                            reading["curiosity"] = .double(min(1, base + lift))
                            reading["epistemicAppetite"] = .object(["unfamiliarity": .double(appetite.unfamiliarity),
                                "closureRate": .double(appetite.closureRate)])
                        }
                    }
                }
                felt = .object(reading)
                given = try JSONValue.parse(JSONEncoder().encode(happening))
                attentionSucceeded("reading", subject: experience.id)
                attentionSucceeded("care", subject: experience.id)
            } catch { attentionFailed("reading", subject: experience.id, error: error); continue }
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            let weighTask = Task { await TurnWeigh.weigh(given, felt: felt, dataRoot: dataRoot) }
            attention.weighing = weighTask
            let outcome = await withTaskCancellationHandler {
                await weighTask.value
            } onCancel: {
                weighTask.cancel()
            }
            attention.weighing = nil
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            switch outcome {
            case .ungrown(let program):
                await tellOrgan(program)
                break weighing
            case .failed(let program, let why):
                tellWeighFailed(program, why: why)
                break weighing
            case .unavailable(let why):
                attentionFailed("weigh", subject: experience.id, error: PersistenceCoreError.ioFailure(why))
                break weighing
            case .worth(let worth, let said):
                attentionSucceeded("weigh", subject: experience.id)
                if case .touches(_, _, _, _, let crossed?) = touch, !happening.watchNews,
                   said?.objectValue?["crossed"] == .bool(true) { care = crossed.care.id }
                var firstWatchNews = happening.watchNews
                if firstWatchNews, let watch = happening.watch {
                    firstWatchNews = !weighed.contains { $0.happening.subject == happening.subject && $0.happening.watch == watch }
                    do {
                        if firstWatchNews {
                            firstWatchNews = !(try await ExperienceStore.at(dataRoot).weighed(watch: watch, subject: happening.subject))
                        }
                    } catch { attentionFailed("weighed", subject: experience.id, error: error); continue }
                }
                weighed.append((experience, happening, care, firstWatchNews ? max(worth, 1) : worth, felt, said, hourOpportunityRead))
            }
        }
        guard !weighed.isEmpty else { return }
        // Preferences may change while the turn program weighs. Leave these inputs unweighed for re-enablement.
        guard !isAdmissionClosed, backgroundThinkingEnabled else { return }
        // No await between these landings: other field work cannot decay the first landing before the last one lands.
        let landing: (at: Date, landed: [(node: AttentionNode, drive: Double)])
        do {
            guard let admitted = try await substrate.land(weighed.map { weight in
                var row: [String: JSONValue] = ["worth": .double(weight.worth), "mode": .string(mode),
                    "door": .string(weight.happening.door), "felt": weight.felt]
                if let said = weight.said { row["said"] = said }
                return (weight.worth, weight.care, weight.happening.subject, weight.happening.words, weight.experience.id, row)
            }, epoch: epoch) else { return }
            landing = admitted
        } catch is CognitiveWriteDiscarded { return }
        catch { attentionFailed("landing", subject: "batch", error: error); return }
        let (at, landings) = (landing.at, landing.landed)
        guard landings.count == weighed.count else {
            attentionFailed("landing", subject: "batch", error: PersistenceCoreError.ioFailure("Attention landing count does not match its input"))
            return
        }
        scheduleDirtyMicrocycle(reason: "attention.land")
        attentionSucceeded("landing", subject: "batch")
        var ready: [String: AttentionCrossing] = [:]
        var hours: [String: (happening: String, opportunity: HourOpportunity)] = [:]
        for (weight, landed) in zip(weighed, landings) {
            if let hour = weight.hour {
                hours[landed.node.key] = (weight.experience.id, hour)
            }
            if landed.drive >= 1 {
                ready[landed.node.key] = AttentionCrossing(node: landed.node, drive: landed.drive, readings: weight.felt,
                    hour: hours[landed.node.key])
            }
        }
        attention.batch = AttentionBatch(at: at, mode: mode, stream: stream,
            crossings: ready.values.sorted { $0.node.key < $1.node.key })
        _ = await finishAttention()
    }

    func weighWaiting(mode: String) async {
        do {
            let waiting = try await Attention.waiting(dataRoot: dataRoot)
            attentionSucceeded("waiting", subject: "record")
            await weigh(waiting, mode: mode)
        }
        catch { attentionFailed("waiting", subject: "record", error: error) }
    }

    public func thoughtSettled() async {
        guard !isAdmissionClosed, attention.opened, !attention.asleep else { return }
        await weighWaiting(mode: "awake")
    }


    /// Admission release or caller cancellation ends this wait; the admitted batch retains its own work.
    private func enterAttention() async -> Bool {
        while attention.admitted {
            let released = attention.released
            await released.park()
            if Task.isCancelled { return false }
        }
        guard !Task.isCancelled else { return false }
        attention.admitted = true
        return true
    }

    private func leaveAttention() {
        attention.admitted = false
        attention.released.resume()
        attention.released = ScopedWaiter()
    }

    /// Finish the admitted batch before another landing, even across record awaits. Retained phases are unsettled work, not a cache:
    /// unfinished rows live with the substrate's application marker and a claimed handoff stays here until settlement.
    private func finishAttention() async -> Bool {
        do {
            if let landing = try await substrate.checkpointAttentionLanding() {
                let rows = try landing.rows.map { try attentionDetail(Attention.weighKind, subject: $0.subject, row: $0.fields,
                    at: landing.at, once: "attention.weigh:" + $0.subject) }
                try await ExperienceStore.at(dataRoot).note(rows, durable: true)
                await substrate.settleAttentionLanding(landing.id)
                attentionSucceeded("checkpoint", subject: "batch")
            }
        } catch is CognitiveWriteDiscarded { return false }
        catch {
            attentionFailed("checkpoint", subject: "batch", error: error)
            return false
        }
        if var batch = attention.batch {
            do {
                while var crossing = batch.crossings.first {
                    if crossing.claimed == nil {
                        guard backgroundThinkingEnabled else {
                            batch.crossings.removeFirst()
                            continue
                        }
                        // Membership must be complete before drive leaves its node.
                        let landed: Attention.Landed
                        var crossedByHappening: [String: JSONValue] = [:]
                        do {
                            landed = try await Attention.landed(on: crossing.node.key, dataRoot: dataRoot)
                            for detail in landed.weighRows {
                                let row = try JSONValue.parse(detail.row).objectValue
                                // Only a crossing the agent's weigh took (`said.crossed`) is shown to the thought as the stance it challenges.
                                guard row?["said"]?.objectValue?["crossed"] == .bool(true) else { continue }
                                crossedByHappening[detail.subject] = row?["felt"]?.objectValue?["touch"]?.objectValue?["crossed"]
                            }
                            guard backgroundThinkingEnabled else {
                                batch.crossings.removeFirst()
                                continue
                            }
                            guard await substrate.attend(crossing.node.key, at: batch.at) != nil else {
                                throw Attention.RecordError.missingNode(crossing.node.key)
                            }
                            attentionSucceeded("claim", subject: crossing.node.key)
                        } catch let error as Attention.RecordError {
                            if case .malformedDetail = error { throw error }
                            attentionFailed("claim", subject: crossing.node.key, error: error)
                            // The node keeps its drive and repair debt; another landing or opening can claim it again.
                            batch.crossings.removeFirst()
                            continue
                        }
                        crossing.claimed = Attended(node: crossing.node, drive: crossing.drive, happenings: landed.happenings,
                            readings: crossing.readings, mode: batch.mode, earlierDrive: landed.earlierDrive,
                            crossedByHappening: crossedByHappening, hour: crossing.hour)
                        batch.crossings[0] = crossing
                        scheduleDirtyMicrocycle(reason: "attention.ignite")
                    }
                    guard let attended = crossing.claimed else { throw Attention.RecordError.missingNode(crossing.node.key) }
                    var row: [String: JSONValue] = ["drive": .double(crossing.drive), "about": .string(crossing.node.about),
                        "happenings": .array(attended.happeningIDs.map { .string($0) }), "mode": .string(batch.mode), "accounted": .bool(true)]
                    if let earlier = attended.earlierDrive { row["earlierDrive"] = try JSONValue.fromEncodable(earlier) }
                    try await ExperienceStore.at(dataRoot).note([try attentionDetail(Attention.igniteKind, subject: crossing.node.key,
                        row: row, at: batch.at, once: crossing.once)], durable: true)
                    attentionSucceeded("claim.record", subject: "batch")
                    if !backgroundThinkingEnabled {
                        attention.returns.append(AttentionReturn(attended: attended, drive: crossing.drive, at: now()))
                    } else {
                        let stream = batch.stream
                        if attended.happenings.contains(where: { $0.happening?.subject == "night" && $0.happening?.door == "sense:night" }) {
                            handoff { await stream.rest(attended) }
                        } else {
                            handoff { await stream.think(attended) }
                        }
                        await substrate.releaseAttentionClaim(crossing.node.key)
                    }
                    batch.crossings.removeFirst()
                }
                attention.batch = nil
            } catch {
                attention.batch = batch
                attentionFailed("claim.record", subject: "batch", error: error)
                return false
            }
        }
        var remaining = attention.returns.count
        while remaining > 0, var returned = attention.returns.first {
            remaining -= 1
            guard let node = returned.attended.node, returned.attended.drive != nil else {
                attentionFailed("return", subject: returned.once,
                    error: PersistenceCoreError.ioFailure("An attention return has no node or drive"))
                return false
            }
            let drive = returned.drive
            if !returned.restored {
                do {
                    if try await substrate.restoreDrive(node.key, drive) {
                        returned.restored = true
                        attentionSucceeded("return", subject: node.key)
                        attention.returns[0] = returned
                        scheduleDirtyMicrocycle(reason: "attention.restore")
                    } else {
                        let error = PersistenceCoreError.ioFailure("Attention node \(node.key) is missing during drive return.")
                        if drive > 0 { throw error }
                        attentionFailed("return", subject: node.key, error: error)
                    }
                } catch {
                    attentionFailed("return", subject: node.key, error: error)
                    attention.returns.removeFirst()
                    attention.returns.append(returned)
                    continue
                }
            }
            do {
                var row: [String: JSONValue] = ["drive": .double(drive),
                    "happenings": .array(returned.attended.happenings.map { .string($0.id) })]
                if let earlier = returned.attended.earlierDrive { row["earlierDrive"] = try JSONValue.fromEncodable(earlier) }
                try await ExperienceStore.at(dataRoot).note([try attentionDetail(Attention.restoreKind, subject: node.key,
                    row: row, at: returned.at, once: returned.once)], durable: true)
                attentionSucceeded("return.record", subject: node.key)
                attention.returns.removeFirst()
            } catch {
                attentionFailed("return.record", subject: node.key, error: error)
                return false
            }
        }
        return attention.returns.isEmpty
    }

    private func attentionDetail(_ kind: String, subject: String, row: [String: JSONValue], at: Date, once: String) throws -> ExperienceStore.Detail {
        .init(source: Attention.detailSource, at: at, subject: subject, kind: kind,
              row: Data(try JSONValue.object(row).serialize(pretty: false).utf8), once: once)
    }

    public func restoreDrive(_ attended: Attended, returning drive: Double) async {
        guard attended.node != nil, attended.drive != nil else { return }
        attention.returns.append(AttentionReturn(attended: attended, drive: drive, at: now()))
        guard await enterAttention() else { return }
        defer { leaveAttention() }
        _ = await finishAttention()
    }

    func igniteReady(mode: String) async {
        guard !isAdmissionClosed else { return }
        guard await enterAttention() else { return }
        defer { leaveAttention() }
        guard !isAdmissionClosed, await finishAttention(), backgroundThinkingEnabled, !attention.asleep, let stream = attention.stream else { return }
        let ready = await substrate.igniting()
        let crossings = ready.nodes.map { AttentionCrossing(node: $0.node, drive: $0.drive, readings: nil, hour: nil) }
        attention.batch = AttentionBatch(at: ready.at, mode: mode, stream: stream, crossings: crossings)
        _ = await finishAttention()
    }


    public func fellAsleep() {
        guard !attention.asleep else { return }
        attention.asleep = true
        attention.stateChangedAt = Date()
    }

    public func woke(_ reason: String) async {
        guard attention.asleep else { return }
        let previousChangedAt = attention.stateChangedAt
        // The wake is claimed before the first suspension: a second caller during the note finds the agent awake, so one sleep has one wake.
        attention.asleep = false
        attention.stateChangedAt = Date()
        do { try await note(Attention.wakeKind, subject: "sleep", row: ["reason": .string(reason)]) }
        catch {
            attention.asleep = true
            attention.stateChangedAt = previousChangedAt
            attentionFailed("wake", subject: "sleep", error: error)
            return
        }
        attentionSucceeded("wake", subject: "sleep")
        guard !isAdmissionClosed else { return }
        HeldSends.publish(dataRoot: dataRoot)
        await igniteReady(mode: "waking")
        await weighWaiting(mode: "waking")
    }

    public var isAsleep: Bool { attention.asleep }
    public var attentionStateChangedAt: Date { attention.stateChangedAt }

    public func recordRequestedNight(at: Date) async throws {
        guard !isAdmissionClosed, !Task.isCancelled else { throw CancellationError() }
        let rest = try await restReading(at: at)
        guard !isAdmissionClosed, !Task.isCancelled else { throw CancellationError() }
        try await note(Attention.nightKind, subject: "night", row: ["rule": .string("requested"), "rest": rest])
    }

    /// Re-read presence at admission: nil admits the night; a refusal names the body fact that changed.
    public func admitNight(_ attended: Attended, at: Date) async throws -> String? {
        try Task.checkCancellation()
        guard !isAdmissionClosed else { return "The mind is closing." }
        guard let presence = PersonPresence.read(dataRoot: dataRoot, now: at).transition else { return "The user's presence is unknown." }
        guard !presence.here else { return "The user is here." }
        guard at.timeIntervalSince(presence.since) >= 1800 else { return "The user has been away for less than 30 minutes." }
        if let lastTurn = try personTurnAt(), at.timeIntervalSince(lastTurn) < 900 { return "A verified user turn occurred within 15 minutes." }
        let rest = try await restReading(at: at)
        try Task.checkCancellation()
        guard !isAdmissionClosed else { return "The mind is closing." }
        try await note(Attention.nightKind, subject: "night", row: [
            "happenings": .array(attended.happeningIDs.map { .string($0) }), "rest": rest,
            "rule": .string(attended.happenings.contains { $0.happening?.kind == .body } ? "body" : "weigh")])
        return nil
    }


    func feltReading(touch: CareTouchReading, node: String, door: String, mode: String, at: Date) async throws -> JSONValue {
        var felt: [String: JSONValue] = ["mode": .string(mode)]
        switch touch {
        case .touches(let care, let standout, let bar, let charge, let crossed):
            var reading: [String: JSONValue] = ["care": .string(care.about), "id": .string(care.id.uuidString),
                "standout": standout.map(JSONValue.double) ?? .null, "bar": .double(bar), "charge": .double(charge),
                "depth": .string(care.depth.rawValue), "seed": .bool(care.origin == .seed)]
            if let crossed, let stance = crossed.care.stance {
                reading["crossed"] = .object(["id": .string(crossed.care.id.uuidString), "care": .string(crossed.care.about),
                    "stance": .string(stance.text), "unless": .string(stance.wouldChangeMind),
                    "standout": .double(crossed.standout), "bar": .double(crossed.bar)])
            }
            felt["touch"] = .object(reading)
        case .unavailable(let why): throw PersistenceCoreError.ioFailure("Care matching is unavailable: " + why)
        case .none: felt["touch"] = .null
        }
        let thoughts = try await Attention.thoughts(dataRoot: dataRoot, now: at)
            .filter { $0.thought?.kind == node && $0.thought?.through.contains(door) == true
                && ["hit", "empty"].contains($0.outcome?.status ?? "") }
        let hits = thoughts.filter { $0.outcome?.status == "hit" || $0.claims.contains { $0.claim == Thought.careMoved } }.count
        felt["yield"] = .object(["hits": .int(Int64(hits)), "tries": .int(Int64(thoughts.count))])
        felt["presence"] = .string(PersonPresence.read(dataRoot: dataRoot, now: at).line)
        let quiet = try TurnQuietHoursWindow.checkedRead(dataRoot: dataRoot)
        felt["quiet"] = .bool(quiet?.contains(hour: Calendar.current.component(.hour, from: at)) == true)
        let activity = await ChatTurnSteering.shared.turnActivityOrSeed(for: dataRoot, at: at)
        felt["busy"] = .object(["open": .int(Int64(ChatTurnSteering.liveSessions(dataRoot: dataRoot).count)),
                                "idleMinutes": .double(max(0, at.timeIntervalSince(activity)) / 60)])
        if let affect = await substrate.attentionAffect() {
            felt["affect"] = .object(["arousal": .double(affect.arousal), "taskPressure": .double(affect.taskPressure), "warmth": .double(affect.warmth)])
        } else { felt["affect"] = .null }
        let body = await organismSnapshot()
        felt["body"] = body.enabled ? .object(["fatigue": .double(body.chemicalState.fatigue), "curiosity": .double(body.chemicalState.curiosity),
                                              "vigilance": .double(body.chemicalState.vigilance), "novelty": .double(body.chemicalState.novelty)]) : .null
        felt["notebook"] = .object(try AttentionNotebook.read(dataRoot: dataRoot))
        return .object(felt)
    }


    func tellOrgan(_ program: String) async {
        let seed: String?
        do { seed = try await TurnWeigh.seedWeigh(dataRoot: dataRoot) } catch { seed = "The seed's weigh could not be read: " + error.localizedDescription }
        Attention.post(Happening(.body, subject: "turn", door: "stem", who: "self",
            words: "New organ to grow: weigh(h, felt), the worth to you of what nobody asked about; until your turn program has it, the world waits. "
                + "ability.read {id:\"turn\"} shows the seed's beside yours; ability.save {id:\"turn\", edits, why} grows yours.",
            once: "organ:weigh:" + program, shows: seed), dataRoot: dataRoot)
    }

    /// The agent's `weigh` failed: what it would weigh waits, and the repair is the agent's, said once per program.
    func tellWeighFailed(_ program: String, why: String) {
        attentionLog("weigh failed in turn program %@: %@", String(program.prefix(12)), why)
        Attention.post(Happening(.body, subject: "turn", door: "stem", who: "self",
            words: "Your weigh(h, felt) did not return a worth, so what nobody asked about waits until it does. ability.read {id:\"turn\"} shows yours "
                + "beside the seed's; ability.save {id:\"turn\", edits, why} mends it.",
            once: "organ:weigh-failed:" + program, shows: why), dataRoot: dataRoot)
    }

    func note(_ kind: String, subject: String, row: [String: JSONValue]) async throws {
        try await Attention.note(kind, subject: subject,
            row: Data(try JSONValue.object(row).serialize(pretty: false).utf8), dataRoot: dataRoot)
    }

    private func attentionFailed(_ operation: String, subject: String, error: Error) {
        attentionLog("Attention %@ for %@ is unfinished: %@", operation, subject, error.localizedDescription)
        RepairOwed.owe(dataRoot, id: "attention:" + operation + ":" + subject, kind: .act,
            operation: "attention." + operation + ":" + subject, owner: subject, words: error.localizedDescription,
            lever: "Repair the named attention source or record; its unfinished input remains owed.")
    }

    private func attentionSucceeded(_ operation: String, subject: String) {
        RepairOwed.settle(dataRoot, operation: "attention." + operation + ":" + subject,
            evidence: .init(source: "attention", id: subject))
    }

    nonisolated func attentionLog(_ format: String, _ arguments: CVarArg...) {
        FileHandle.standardError.write(Data(("[Attention] " + String(format: format, arguments: arguments) + "\n").utf8))
    }
}
