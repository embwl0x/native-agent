import Foundation
import SenseCore
import MindCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Attention.swift` | Admit committed attention, serialize weighing, ignite thoughts and settle sleep; a thought opens only where `mayThink` answers, and what waited for that opens when it comes; a dream opens its thought without waking the mind |

extension NativeCognitionRuntime: AttentionIntake {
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
        let read = Set(owed.map(\.id))
        owed += attention.openingHappenings.values.filter { !read.contains($0.id) }
        attention.openingHappenings.removeAll()
        attention.opened = true
        HeldSends.publish(dataRoot: dataRoot)
        await HeldSends(dataRoot: dataRoot).reviewSilence()
        await open(owed)
        await igniteReady(mode: "awake")
        await hearOwed()
    }

    private func matchCommittedCausalHappenings() async {
        do {
            try await releaseCommittedCauses(of: DeskStore(dataRoot: dataRoot).liveState().items.compactMap(MyQueue.causalEntry))
        } catch {
            attentionFailed("opening", subject: "declared happenings", error: error)
        }
    }

    func releaseCommittedCauses(of entries: [MyQueue.Entry]) async throws {
        let at = now()
        let waits = entries.compactMap { entry -> (declaration: String, kind: Happening.Kind, subject: String, since: Date)? in
            guard !MyQueue.isOver(entry, at: at), let wait = entry.step.causalWait,
                  case let .happening(kind, subject) = wait.trigger, let since = DeskClock.parseISO(wait.since) else { return nil }
            return (MyQueue.causalPrefix(entry.item.handle, wait), kind, subject, since)
        }
        let committed = try await ExperienceStore.at(dataRoot).committedHappenings(matching: waits.map {
            (kind: $0.kind, subject: $0.subject, since: NativeTimestampFormat.fractionalZulu($0.since))
        })
        for wait in waits {
            let latest = committed.last(where: { experience in
                guard let happening = experience.happening, !MyQueue.isCausalMoment(happening), happening.kind == wait.kind,
                      happening.subject == wait.subject, happening.canAnswer, !AgentConversationStore.carriesNoReply(happening) else { return false }
                return DeskClock.parseISO(experience.at).map { $0 > wait.since } == true
            })
            guard let latest else { continue }
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            await releaseCausalMoments(.happening(latest), only: [wait.declaration])
        }
    }

    public func took(_ experience: Experience) async {
        guard !isAdmissionClosed, let happening = experience.happening else { return }
        if !MyQueue.isCausalMoment(happening) {
            await releaseCausalMoments(.happening(experience))
            let name = "happening:" + happening.kind.rawValue + ":" + happening.subject
            if happening.canAnswer, !AgentConversationStore.carriesNoReply(happening),
               pursuitCandidates.contains(where: { item in
                   guard let step = item.step, step.watch != nil, happening.subject != "queue:" + item.handle else { return false }
                   return MyQueue.signals(step, at: now()).contains(name)
               }) {
                await releaseSignal(name, peers: (happening.peers ?? []) + (experience.steeredBy ?? []),
                                    elevated: happening.elevated ?? [], access: happening.taskAccess)
            }
        }
        if happening.subject == Birth.helloSubject { await thinkingBecamePossible() }
        if happening.signal == "person.away", happening.door == "presence" { await senseHour(experience) }
        guard !isAdmissionClosed else { return }
        let held = Self.caresListen(to: happening)
        if !attention.opened {
            if happening.owed { attention.openingHappenings[experience.id] = experience }
            if !attention.opening, let stream = attention.stream { await installStream(stream) }
            return
        }
        if held { hold(experience) }
        if happening.owed {
            if attention.asleep, !happening.isDream { await woke("something owed arrived") }
            guard !isAdmissionClosed else { return }
            await open([experience])
            return
        }
        if attention.asleep {
            if happening.signal == "person.here" { await woke("the user arrived") }
            return
        }
        if !held { await weigh([experience], mode: "awake") }
    }

    public func arrived() async {
        guard !isAdmissionClosed else { return }
        if attention.asleep { await woke("a message arrived") }
    }

    func handoff(_ work: @escaping @Sendable () async -> Void) {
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

    func currentNightInvitations(_ owed: [Experience]) async -> [Experience] {
        let enabled = Self.innerLifeIsOn(defaults: preferenceDefaults)
        var stale: [Experience] = []
        var current: [Experience] = []
        for experience in owed {
            let happening = experience.happening
            if !enabled && (happening?.isDream == true || (happening?.subject == "night" && happening?.door == "sense:night")) {
                stale.append(experience)
            } else { current.append(experience) }
        }
        await Attention.letGo(stale, reason: .cancelled, dataRoot: dataRoot)
        return current
    }

    func open(_ incoming: [Experience]) async {
        let owed = await currentNightInvitations(incoming)
        guard !owed.isEmpty, await greeted(), !isAdmissionClosed, let stream = attention.stream else { return }
        var routes: [String: [Experience]] = [:]
        var mine: [Experience] = []
        for experience in owed {
            if let route = experience.happening?.route, route != Attention.stream {
                routes[route, default: []].append(experience)
                continue
            }
            guard Self.innerLifeIsOn(defaults: preferenceDefaults) else { continue }
            if experience.happening?.subject == "night", experience.happening?.door == "sense:night" {
                let attended = Attended(happenings: [experience], readings: nil, mode: "night")
                handoff { await stream.rest(attended) }
                continue
            }
            mine.append(experience)
        }
        for (session, happenings) in routes { handoff { await stream.returnTo(session, happenings) } }
        guard !mine.isEmpty else { return }
        let attended = Attended(happenings: mine, readings: nil, mode: attention.asleep ? "waking" : "awake")
        handoff { await stream.think(attended) }
    }

    private static func attendsNight(_ happenings: [Experience]) -> Bool {
        happenings.contains { $0.happening?.subject == "night" && $0.happening?.door == "sense:night" }
    }

    static func thoughtSurface(_ happenings: [Experience]) -> String {
        happenings.contains { $0.happening?.isHour == true } ? studioWanderSurface : "chat"
    }

    func mayThink(with surface: String) async -> Bool {
        guard Self.innerLifeIsOn(defaults: preferenceDefaults), await greeted() else { return false }
        return await readyModel(for: surface) != nil
    }

    func readyModel(for surface: String) async -> ModelAdmission? {
        await readiness(for: surface).admission
    }

    func readiness(for surface: String) async -> ProviderRouter.Thinking {
        let router = ProviderRouter(dataRoot: dataRoot)
        let current = await router.thinking(with: surface)
        guard current.admission == nil, attention.waitsToThink.insert(surface).inserted else { return current }
        return await router.thinking(with: surface)
    }

    private func greeted() async -> Bool {
        if await helloSaid() { return true }
        attention.waitsForHello = true
        return await helloSaid()
    }

    private func helloSaid() async -> Bool {
        do { return try await Birth.helloSaid(dataRoot: dataRoot) }
        catch {
            attentionLog("Whether the hello was said could not be read, so thoughts open: %@", error.localizedDescription)
            return true
        }
    }

    func thinkingBecamePossible() async {
        guard !isAdmissionClosed else { return }
        var ready = false
        if attention.waitsForHello, await helloSaid() {
            attention.waitsForHello = false
            ready = true
        }
        for surface in attention.waitsToThink {
            if await readyModel(for: surface) != nil, attention.waitsToThink.remove(surface) != nil { ready = true }
        }
        guard ready, !isAdmissionClosed else { return }
        do {
            await open(try await Attention.owed(dataRoot: dataRoot))
        } catch { attentionFailed("opening", subject: "owed", error: error) }
        await igniteReady(mode: "awake")
        await hearOwedNews()
    }

    func reofferQueueMoments() async {
        guard attention.opened, !isAdmissionClosed else { return }
        do {
            let owed = try await Attention.owed(dataRoot: dataRoot).filter {
                guard let happening = $0.happening, let route = happening.route, route != Attention.stream else { return false }
                return happening.kind == .moment || WorkConversation.handle(route) != nil
            }
            guard !isAdmissionClosed else { return }
            await open(owed)
        } catch { attentionFailed("queue", subject: "owed", error: error) }
    }


    func weigh(_ experiences: [Experience], mode: String, hearings: [String: HappeningHearing] = [:]) async {
        var hearings = hearings, asking = mode == "awake"
        let experiences = experiences.filter { hearings[$0.id] != nil || attention.hearings[$0.id] == nil }
        for experience in experiences where hearings[experience.id] == nil && experience.happening.map(Self.caresListen) == true {
            let hearing = await hear(experience, asking: asking)
            hearings[experience.id] = hearing
            if hearing.near == nil { asking = false }
        }
        await weighAdmitted(experiences, mode: mode, hearings: hearings)
        await tellMovedCares()
    }

    private func weighAdmitted(_ experiences: [Experience], mode: String, hearings: [String: HappeningHearing]) async {
        guard !isAdmissionClosed else { return }
        let epoch = await substrate.forgettingEpochs().mind
        guard await enterAttention() else { return }
        defer { leaveAttention() }
        guard !isAdmissionClosed, await finishAttention(), backgroundThinkingEnabled, !attention.asleep, let stream = attention.stream else { return }
        let feltAt = now()
        var weighed: [(experience: Experience, happening: Happening, care: UUID?, node: String, worth: Double, whole: Double,
            felt: JSONValue, said: JSONValue?, previous: JSONValue?, digest: String?)] = []
        weighing: for experience in experiences {
            guard !isAdmissionClosed else { return }
            guard let happening = experience.happening, !happening.owed else { continue }
            do {
                if try await Attention.weighed(experience.id, dataRoot: dataRoot) { continue }
            }
            catch { attentionFailed("weighed", subject: experience.id, error: error); continue }
            var care: UUID?
            let hearing = hearings[experience.id]
            if hearing != nil {
                if case .touches(let nearest, _, _, _, let crossed, let answers)? = hearing?.touch, !happening.watchNews {
                    care = happening.matures == nil ? crossed?.care.id ?? answers?.care.id ?? nearest.id : nearest.id
                }
            } else if happening.kind == .self, let selected = happening.care {
                guard let id = UUID(uuidString: selected) else {
                    attentionFailed("care", subject: experience.id,
                        error: PersistenceCoreError.ioFailure("Invalid selected care identity: " + selected))
                    continue
                }
                care = id
            }
            let felt: JSONValue
            let given: JSONValue
            let weighingInput: JSONValue
            let nodeKey: String
            var landedBefore: Double?
            do {
                let node = try await substrate.attentionNode(care: care, subject: happening.subject, words: happening.words)
                nodeKey = node.key
                if let earlier = happening.matures {
                    let before: (node: String, worth: Double)?
                    if let sibling = weighed.last(where: { $0.experience.id == earlier }) { before = (sibling.node, sibling.whole) }
                    else { before = try await Attention.weighedWorth(earlier, dataRoot: dataRoot) }
                    guard let before else { continue weighing }
                    guard before.node == node.key else {
                        throw PersistenceCoreError.ioFailure("Happening \(experience.id) matures \(earlier) but lands on another node.")
                    }
                    landedBefore = before.worth
                }
                let feeling = try await feltReading(touch: hearing?.touch ?? .none, heard: hearing?.passage, care: care,
                    mode: mode, at: feltAt)
                guard var reading = feeling.objectValue else { throw CocoaError(.coderReadCorrupt) }
                if happening.subject == "night", happening.door == "sense:night" {
                    guard let shows = happening.shows else { throw PersistenceCoreError.ioFailure("The night line has no rest facts.") }
                    reading["rest"] = try JSONValue.parse(Data(shows.utf8))
                }
                if happening.isHour {
                    guard let shows = happening.shows,
                          case .object(let hour) = try JSONValue.parse(Data(shows.utf8)),
                          let rest = hour["rest"], let curiosity = hour["curiosity"] else {
                        throw PersistenceCoreError.ioFailure("The hour line has no rest or curiosity facts.")
                    }
                    reading["rest"] = rest
                    reading["curiosity"] = curiosity
                }
                felt = .object(reading)
                if let sibling = weighed.last(where: { $0.node == nodeKey && Attention.sameSubject($0.experience, experience) }) {
                    reading["previous"] = Attention.previous(sibling.experience, worth: sibling.worth, said: sibling.said)
                } else {
                    reading["previous"] = try await ExperienceStore.at(dataRoot).previousWeighing(on: nodeKey, for: experience, epoch: epoch)
                }
                weighingInput = .object(reading)
                given = try JSONValue.parse(JSONEncoder().encode(happening))
            } catch { attentionFailed("reading", subject: experience.id, error: error); continue }
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            let weighTask = Task { await TurnWeigh.weigh(given, felt: weighingInput, dataRoot: dataRoot) }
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
                let digest = try? TurnWeigh.weighing(given, weighingInput).serializedSHA256()
                weighed.append((experience, happening, care, nodeKey, max(0, worth - (landedBefore ?? 0)), worth, felt, said,
                                weighingInput.objectValue?["previous"], digest))
            }
        }
        guard !weighed.isEmpty else { return }
        guard !isAdmissionClosed, backgroundThinkingEnabled else { return }
        let landing: (at: Date, landed: [(node: AttentionNode, drive: Double)], direct: [AttentionLanding.Row]?)
        do {
            guard let admitted = try await substrate.land(weighed.map { weight in
                var row: [String: JSONValue] = ["worth": .double(weight.worth), "mode": .string(mode),
                    "door": .string(weight.happening.door), "about": .string(weight.happening.subject), "felt": weight.felt]
                if weight.happening.summaries > 0 { row["summaries"] = .int(Int64(weight.happening.summaries)) }
                row["previous"] = weight.previous
                row["input_digest"] = weight.digest.map(JSONValue.string)
                if epoch != 0 { row["epoch"] = .string(String(epoch)) }
                if let said = weight.said { row["said"] = said }
                if let earlier = weight.happening.matures {
                    row["matures"] = .string(earlier)
                    row["weighed"] = .double(weight.whole)
                }
                return (weight.worth, weight.care, weight.happening.subject, weight.happening.words, weight.experience.id, row)
            }, epoch: epoch) else { return }
            if let rows = admitted.direct {
                try await recordWeighing(rows, at: admitted.at)
                return
            }
            landing = admitted
        } catch is CognitiveWriteDiscarded { return }
        catch { attentionFailed("landing", subject: "batch", error: error); return }
        let (at, landings) = (landing.at, landing.landed)
        guard landings.count == weighed.count else {
            attentionFailed("landing", subject: "batch", error: PersistenceCoreError.ioFailure("Attention landing count does not match its input"))
            return
        }
        scheduleDirtyMicrocycle(reason: "attention.land")
        var ready: [String: AttentionCrossing] = [:]
        for (weight, landed) in zip(weighed, landings) where landed.drive >= 1 {
            ready[landed.node.key] = AttentionCrossing(node: landed.node, drive: landed.drive, readings: weight.felt)
        }
        attention.batch = AttentionBatch(epoch: epoch, at: at, mode: mode, stream: stream,
            crossings: ready.values.sorted { $0.node.key < $1.node.key })
        _ = await finishAttention()
    }

    func weighWaiting(mode: String) async {
        do {
            await weigh(try await Attention.waiting(dataRoot: dataRoot), mode: mode)
        }
        catch { attentionFailed("waiting", subject: "record", error: error) }
    }

    public func thoughtSettled() async {
        guard !isAdmissionClosed, attention.opened, !attention.asleep else { return }
        await weighWaiting(mode: "awake")
    }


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

    private func recordWeighing(_ rows: [AttentionLanding.Row], at: Date) async throws {
        let details = try rows.map { try attentionDetail(Attention.weighKind, subject: $0.subject, row: $0.fields,
            at: at, once: "attention.weigh:" + $0.subject) }
        try await ExperienceStore.at(dataRoot).note(details, durable: true)
    }

    private func finishAttention() async -> Bool {
        do {
            if let landing = try await substrate.checkpointAttentionLanding() {
                try await recordWeighing(landing.rows, at: landing.at)
                await substrate.settleAttentionLanding(landing.id)
            }
        } catch is CognitiveWriteDiscarded { return false }
        catch {
            attentionFailed("checkpoint", subject: "batch", error: error)
            return false
        }
        if var batch = attention.batch {
            do {
                while var crossing = batch.crossings.first {
                    if crossing.claimed != nil, batch.epoch != (await substrate.forgettingEpochs()).mind { break }
                    if crossing.claimed == nil {
                        guard backgroundThinkingEnabled else {
                            batch.crossings.removeFirst()
                            continue
                        }
                        let landed: Attention.Landed
                        let claim: AttentionClaim
                        let judgments: [String: Attended.Judgment]
                        do {
                            landed = try await Attention.landed(on: crossing.node.key, dataRoot: dataRoot)
                            let surface = Self.attendsNight(landed.happenings) ? "dream" : Self.thoughtSurface(landed.happenings)
                            guard await mayThink(with: surface) else {
                                batch.crossings.removeFirst()
                                continue
                            }
                            judgments = try Attended.judgments(landed.weighRows, members: landed.happenings,
                                epoch: batch.epoch)
                            guard backgroundThinkingEnabled else {
                                batch.crossings.removeFirst()
                                continue
                            }
                            guard let held = try await substrate.attend(crossing.node, drive: crossing.drive, at: batch.at, epoch: batch.epoch) else {
                                throw Attention.RecordError.missingNode(crossing.node.key)
                            }
                            claim = held
                        } catch is CognitiveWriteDiscarded {
                            break
                        } catch let error as Attention.RecordError {
                            if case .malformedDetail = error { throw error }
                            attentionFailed("claim", subject: crossing.node.key, error: error)
                            batch.crossings.removeFirst()
                            continue
                        }
                        crossing.claimed = Attended(claim: claim, happenings: landed.happenings,
                            readings: crossing.readings, mode: batch.mode, earlierDrive: landed.earlierDrive,
                            judgments: judgments)
                        batch.crossings[0] = crossing
                        scheduleDirtyMicrocycle(reason: "attention.ignite")
                    }
                    guard let attended = crossing.claimed else { throw Attention.RecordError.missingNode(crossing.node.key) }
                    var row: [String: JSONValue] = ["drive": .double(crossing.drive), "about": .string(crossing.node.about),
                        "happenings": .array(attended.happeningIDs.map { .string($0) }), "mode": .string(batch.mode), "accounted": .bool(true)]
                    if let earlier = attended.earlierDrive { row["earlierDrive"] = try JSONValue.fromEncodable(earlier) }
                    try await ExperienceStore.at(dataRoot).note([try attentionDetail(Attention.igniteKind, subject: crossing.node.key,
                        row: row, at: batch.at, once: crossing.once)], durable: true)
                    guard batch.epoch == (await substrate.forgettingEpochs()).mind else { break }
                    if !backgroundThinkingEnabled {
                        attention.returns.append(AttentionReturn(attended: attended, drive: crossing.drive, at: now()))
                    } else {
                        let stream = batch.stream
                        if Self.attendsNight(attended.happenings) {
                            handoff { await stream.rest(attended) }
                        } else {
                            handoff { await stream.think(attended) }
                        }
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
        while let returned = attention.returns.first {
            guard let claim = returned.attended.claim else {
                attention.returns.removeFirst()
                continue
            }
            let node = claim.node
            let drive = returned.drive
            if !returned.restored {
                do {
                    guard try await substrate.restoreDrive(claim, drive) else {
                        throw PersistenceCoreError.ioFailure("Attention claim for \(node.key) is missing during drive return.")
                    }
                    attention.returns[0].restored = true
                    scheduleDirtyMicrocycle(reason: "attention.restore")
                } catch {
                    if !(error is CognitiveWriteDiscarded) { attentionFailed("return", subject: node.key, error: error) }
                    attention.returns.removeFirst()
                    continue
                }
            }
            guard claim.epoch == (await substrate.forgettingEpochs()).mind else {
                attention.returns.removeFirst()
                continue
            }
            do {
                var row: [String: JSONValue] = ["drive": .double(drive),
                    "happenings": .array(returned.attended.happenings.map { .string($0.id) })]
                if let earlier = returned.attended.earlierDrive { row["earlierDrive"] = try JSONValue.fromEncodable(earlier) }
                try await ExperienceStore.at(dataRoot).note([try attentionDetail(Attention.restoreKind, subject: node.key,
                    row: row, at: returned.at, once: returned.once)], durable: true)
                attention.returns.removeFirst()
            } catch {
                attentionFailed("return.record", subject: node.key, error: error)
                return false
            }
        }
        return true
    }

    func attentionDetail(_ kind: String, subject: String, row: [String: JSONValue], at: Date, once: String) throws -> ExperienceStore.Detail {
        .init(source: Attention.detailSource, at: at, subject: subject, kind: kind,
              row: Data(try JSONValue.object(row).serialize(pretty: false).utf8), once: once)
    }

    func spend(_ claim: AttentionClaim) async {
        guard !attention.returns.contains(where: { $0.attended.claim?.id == claim.id }) else { return }
        await substrate.spend(claim)
    }

    public func restoreDrive(_ attended: Attended, returning drive: Double) async {
        guard attended.claim != nil else { return }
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
        let crossings = ready.nodes.map { AttentionCrossing(node: $0.node, drive: $0.drive, readings: nil) }
        attention.batch = AttentionBatch(epoch: ready.epoch, at: ready.at, mode: mode, stream: stream, crossings: crossings)
        _ = await finishAttention()
    }


    public func fellAsleep() {
        guard !attention.asleep else { return }
        attention.asleep = true
        attention.stateChangedAt = Date()
    }

    public func woke(_ reason: String) async {
        guard attention.asleep else { return }
        attention.asleep = false
        attention.stateChangedAt = Date()
        do { try await note(Attention.wakeKind, subject: "sleep", row: ["reason": .string(reason)]) }
        catch { attentionFailed("wake", subject: "sleep", error: error) }
        guard !isAdmissionClosed else { return }
        HeldSends.publish(dataRoot: dataRoot)
        await HeldSends(dataRoot: dataRoot).reviewSilence()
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
        guard Self.innerLifeIsOn(defaults: preferenceDefaults) else { return "My inner life is off." }
        try await note(Attention.nightKind, subject: "night", row: [
            "happenings": .array(attended.happeningIDs.map { .string($0) }), "rest": rest,
            "rule": .string(attended.happenings.contains { $0.happening?.kind == .body } ? "body" : "weigh")])
        return nil
    }


    func feltReading(touch: CareTouchReading, heard: String?, care: UUID?, mode: String, at: Date) async throws -> JSONValue {
        var felt: [String: JSONValue] = ["mode": .string(mode)]
        switch touch {
        case .touches(let care, let standout, let bar, let charge, let crossed, let answers):
            var reading: [String: JSONValue] = ["care": .string(care.about), "id": .string(care.id.uuidString),
                "standout": standout.map(JSONValue.double) ?? .null, "bar": .double(bar), "charge": .double(charge),
                "depth": .string(care.depth.rawValue), "seed": .bool(care.origin == .seed)]
            if let crossed, let stance = crossed.care.stance {
                reading["crossed"] = .object(["id": .string(crossed.care.id.uuidString), "care": .string(crossed.care.about),
                    "stance": .string(stance.text), "unless": .string(stance.wouldChangeMind),
                    "standout": .double(crossed.standout), "bar": .double(crossed.bar)])
            }
            if let answers {
                reading["answers"] = .object(["id": .string(answers.care.id.uuidString), "care": .string(answers.care.about),
                    "question": .string(answers.question), "standout": .double(answers.standout), "bar": .double(answers.bar)])
            }
            if let heard { reading["heard"] = .string(heard) }
            felt["touch"] = .object(reading)
        case .unavailable(let why): throw PersistenceCoreError.ioFailure("Care matching is unavailable: " + why)
        case .off: felt["touch"] = .object(["unavailable": .string("Embeddings are switched off.")])
        case .none: felt["touch"] = .null
        }
        let use = try await self.use(of: care)
        felt["yield"] = .object(["hits": .int(Int64(use.stood)), "tries": .int(Int64(use.stood + use.passed))])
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
                + "ability.read {id:\"turn\",function:\"weigh\"} shows both bodies; ability.save {id:\"turn\", edits, why} grows yours.",
            once: "organ:weigh:" + program, shows: seed), dataRoot: dataRoot)
    }

    func tellWeighFailed(_ program: String, why: String) {
        attentionLog("weigh failed in turn program %@: %@", String(program.prefix(12)), why)
        Attention.post(Happening(.body, subject: "turn", door: "stem", who: "self",
            words: "Your weigh(h, felt) did not return a worth, so what nobody asked about waits until it does. ability.read {id:\"turn\",function:\"weigh\"} shows yours "
                + "beside the seed's; ability.save {id:\"turn\", edits, why} mends it.",
            once: "organ:weigh-failed:" + program, shows: why), dataRoot: dataRoot)
    }

    func note(_ kind: String, subject: String, row: [String: JSONValue]) async throws {
        try await Attention.note(kind, subject: subject,
            row: Data(try JSONValue.object(row).serialize(pretty: false).utf8), dataRoot: dataRoot)
    }

    func attentionFailed(_ operation: String, subject: String, error: Error) {
        attentionLog("Attention %@ for %@ is unfinished: %@", operation, subject, error.localizedDescription)
    }

    nonisolated func attentionLog(_ format: String, _ arguments: CVarArg...) {
        unsafe FileHandle.standardError.write(Data(("[Attention] " + String(format: format, arguments: arguments) + "\n").utf8))
    }
}
