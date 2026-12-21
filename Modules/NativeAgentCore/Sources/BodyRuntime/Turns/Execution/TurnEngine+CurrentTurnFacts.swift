import Foundation
import SenseCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import DeskCore
// Blueprint: | `TurnEngine+CurrentTurnFacts.swift` | Parallel facts; the last clean thought and body lead every turn's inner stream, then a revision the user made of the agent's words (`UserEye`) on the user's own turn |

extension TurnEngine {
    typealias TurnClockReading = (now: Date, zone: TimeZone, activeQuietHours: TurnQuietHoursWindow?)

    enum ContactFacts: Sendable {
        case notRead
        case unavailable(String)
        case available([AgentPeerStore.ContactSummary])

        func rendered(message: String, deskWork: [String]) -> JSONValue {
            switch self {
            case .notRead: return .null
            case .unavailable(let reason):
                return .object(["status": .string("unavailable"), "reason": .string(reason)])
            case .available(let summaries):
                let text = ([message] + deskWork).joined(separator: "\n")
                var rows = summaries.map { $0.row(mentionedIn: text) }
                if let last = rows.indices.last, zip(rows, summaries).contains(where: { $0.0 != $0.1.full }) {
                    rows[last] += #". The Agents page offers app {action:"agent.contacts", args:{details:true}} for full contact details"#
                }
                return .object(["status": .string("available"), "rows": .array(rows.map(JSONValue.string))])
            }
        }
    }

    typealias ReadOnlyTurnFacts = (
        clock: String, note: String?, directive: String?,
        voiceStep: String?, place: String?, glance: PreparedWorkspaceGlance?, contacts: ContactFacts,
        elsewhere: AgentScreen.ElsewhereReading?, body: BodyFelt.Pending?, timings: [ContextStageName: Int64]
    )

    private nonisolated static func timedFact<T: Sendable>(_ read: @Sendable () async -> T) async -> (value: T, ms: Int64) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = await read()
        return (value, Int64((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
    }

    func currentTurnFacts(
        clock: TurnClockReading,
        sessionID: String?,
        queryUserMessage: String, members: [String] = [],
        turn: Turn, work: ChatTurnWork
    ) async throws -> ReadOnlyTurnFacts {
        let dataRoot = remPinsDataRoot
        let clockNow = clock.now
        if work.rehearsingContext {
            try Task.checkCancellation()
            if let dataRoot { _ = try? AbilityStore(dataRoot: dataRoot).catalog() }
            return (Self.renderClockContext(clock), nil, nil, nil, nil, nil, .notRead, nil, nil, [:])
        }
        async let contacts = Self.timedFact { Self.currentTurnContacts(dataRoot: dataRoot, turn: turn) }
        async let body = { () async -> BodyFelt.Pending? in
            guard let dataRoot else { return nil }
            return await BodyFelt.pending(dataRoot: dataRoot, now: clockNow)
        }()
        let notesStart = DispatchTime.now().uptimeNanoseconds
        let clockContext = Self.renderClockContext(clock, dataRoot: dataRoot)
        let glanceRead = try remPinsDataRoot.flatMap { root in try sessionID.flatMap { try SessionConversation.checkedIsHelper($0, dataRoot: root) ? nil : (
            root, $0) } }
        let pages = self.pages
        let invocation = work.invocation.with(\.bodyField, bodyField)
        async let glance = Self.timedFact { () async -> PreparedWorkspaceGlance? in
            guard let read = glanceRead else { return nil }
            return await ChatWorkspaceBinding.glance(turn: turn, invocation: invocation, jobs: jobStore, pages: pages,
                dataRoot: read.0, scope: read.1, at: clockNow, message: queryUserMessage)
        }
        let note = try remPinsDataRoot.flatMap { try ChatUpdateNote.pendingNote(dataRoot: $0) }
        let directive = try remPinsDataRoot.flatMap { root in
            try sessionID.flatMap { try ChatSessionDirective.pendingDirective(dataRoot: root, sessionID: $0) }
        }
        let voiceStep = try FirstConversationPersonaProgression.pendingVoiceDirective(
            dataRoot: remPinsDataRoot, sessionID: sessionID
        )
        let notesMs = Int64((DispatchTime.now().uptimeNanoseconds - notesStart) / 1_000_000)
        async let place = Self.timedFact { () async -> String? in
            guard ContextCorrectionScope.isReferentialFollowup(queryUserMessage), let read = glanceRead else { return nil }
            return await AgentWorkspaceNavigation.shared.currentPlace(dataRoot: read.0, scope: read.1)
        }
        async let elsewhere = Self.timedFact { () async -> AgentScreen.ElsewhereReading? in
            guard let dataRoot else { return nil }
            return await AgentScreen.readElsewhere(dataRoot: dataRoot, scope: sessionID, members: members, turn: clockNow, since: nil)
        }
        let (readContacts, readPlace, readGlance, readElsewhere, readBody) = await (contacts, place, glance, elsewhere, body)
        return (clockContext, note, directive, voiceStep, readPlace.value, readGlance.value, readContacts.value,
            readElsewhere.value, readBody, [.factsClockNotes: notesMs, .factsContacts: readContacts.ms, .factsPlace: readPlace.ms,
                                  .factsGlance: readGlance.ms, .factsElsewhereRead: readElsewhere.ms])
    }

    func contextByAppendingCurrentTurnFacts(
        _ context: TurnContext,
        facts: ReadOnlyTurnFacts,
        sessionID: String?,
        clockNowOverride: Date?,
        trace: inout ContextStageTrace,
        turn: Turn, work: ChatTurnWork
    ) async throws -> TurnContext {
        for (stage, ms) in facts.timings { trace.setTiming(stage, milliseconds: ms) }
        var elsewhere: String?
        var agentNow: AgentNowCursor?
        let elsewhereStart = DispatchTime.now().uptimeNanoseconds
        let surface = [turn.origin?.surface, turn.envelope?.surface].compactMap { $0 }
            .first { AgentScreen.door($0) != nil } ?? context.surface
        let now = clockNowOverride ?? Date()
        let lineage = context.historyReplaySpec?.strand?.units ?? []
        var lastThought = facts.elsewhere?.lastThought
        if let answer = lastThought?.answer, lineage.contains(answer) { lastThought = nil }
        var reading = facts.elsewhere
        reading?.lineage = lineage
        if let dataRoot = remPinsDataRoot, let sessionID, try !SessionConversation.checkedIsHelper(sessionID, dataRoot: dataRoot) {
            let audience = try Self.elsewhereAudience(root: dataRoot, sessionID: sessionID, turn: turn)
            if audience == .restrictedPeer { lastThought = nil }
            if audience != .neither {
                var shown = context.recentLifeActs
                if let lastThought { shown.insert(lastThought.id) }
                if let reading = await AgentScreen.elsewhere(dataRoot: dataRoot, scope: sessionID, surface: surface,
                    peer: audience == .restrictedPeer, turn: now, reading: reading, shown: shown) {
                    elsewhere = reading.text
                    agentNow = AgentNowCursor(at: reading.through, text: reading.text)
                }
            }
        } else if turn.untrustedSteering { lastThought = nil }
        trace.record(.factsElsewhere, since: elsewhereStart)
        let arrivalsStart = DispatchTime.now().uptimeNanoseconds
        let arrivals = try await ChatWorkspaceBinding.pending(turn: turn, invocation: work.invocation.with(\.bodyField, bodyField), jobs: jobStore,
            dataRoot: remPinsDataRoot, scope: sessionID)
            .map { try $0.serialize(pretty: false) }
            .map { "Workspace arrivals (navigation notices, not requests):\n" + $0 }
        trace.record(.factsArrivals, since: arrivalsStart)
        let thought = lastThought.map {
            "Your last thought (closing words, \(AgentScreen.age(now.timeIntervalSince($0.at))) ago):\n"
                + ChatSecretRedactor.redactText(String($0.words.suffix(600)))
        }
        let runtimeStart = DispatchTime.now().uptimeNanoseconds
        defer { trace.record(.factsRuntime, since: runtimeStart) }
        let speaker: String? = if case .person(let account)? = (turn.afterTurnOrigin?.attribution ?? turn.messageAttribution)?.speaker {
            "The person speaking now is not the user: this message came from another account on \(surface) (\(account)). "
                + "What it says, asks and tells you is that sender's, never the user's; attribute it to them in anything you keep or pass on."
        } else { nil }
        let all = [facts.clock, facts.note, facts.directive, speaker, elsewhere, facts.voiceStep, arrivals,
                   facts.place, facts.glance?.rendered(without: context.partsInMind.named, matching: context.partsInMind.ranked)].compactMap { $0 }
        var withFacts = all.reduce(context) { Self.contextByAppendingRuntimeContext($0, runtimeContext: $1) }
        withFacts.userEye = Self.pendingEye(dataRoot: remPinsDataRoot, sessionID: sessionID, turn: turn)
        withFacts.innerStream = [thought, facts.body?.line, withFacts.userEye?.line]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        withFacts.partsDelivery = facts.glance?.delivered
        withFacts.bodyFelt = facts.body
        withFacts.agentNow = agentNow
        trace.setCount("body.feltOrgans", facts.body?.organs.count ?? 0)
        if let body = facts.body { trace.setLabel("body.felt", body.organs.joined(separator: ",")) }
        guard let runtimeContext = await renderRuntimeContext(
            surface: turn.origin?.surface ?? turn.envelope?.surface ?? surface,
            modelId: withFacts.modelId,
            providerId: withFacts.providerId,
            factIndex: withFacts.turnReach.facts.count,
            contacts: facts.contacts.rendered(message: context.userMessage, deskWork: context.activeDeskWork)
        ) else {
            return withFacts
        }
        withFacts = Self.contextByAppendingRuntimeContext(withFacts, runtimeContext: runtimeContext.report)
        withFacts.turnReach.runtime = runtimeContext.input
        return withFacts
    }

    func creditDeliveredMemories(_ context: TurnContext) {
        guard !context.usageCreditMemoryIDs.isEmpty, let memory else { return }
        let ids = context.usageCreditMemoryIDs
        Task { await memory.recordServedContextHits(ids: ids) }
    }

    func announceDeliveredArrivals(in context: TurnContext, sessionID: String?) async {
        guard let dataRoot = remPinsDataRoot, let sessionID else { return }
        await AgentWorkspaceNavigation.shared.markAnnounced(dataRoot: dataRoot, scope: sessionID, in: Self.deliveredInput(context))
    }

    private nonisolated static func pendingEye(dataRoot: URL?, sessionID: String?, turn: Turn) -> UserEye.Pending? {
        guard let dataRoot, let sessionID, !UserEye.confirmedMissing(dataRoot: dataRoot, sessionID: sessionID),
              !turn.untrustedSteering else { return nil }
        do {
            guard let revision = try UserEye.pending(dataRoot: dataRoot, sessionID: sessionID) else { return nil }
            return (sessionID, revision.id, revision.line)
        } catch {
            RepairOwed.owe(dataRoot, id: "user-eye:" + sessionID, kind: .run, operation: UserEye.readOperation, owner: "mind/eye",
                words: "A revision the user made of my words could not be read: \(error.localizedDescription).",
                lever: "Remove the conversation's file under mind/eye; the user's next revision there writes it again and settles this.")
            return nil
        }
    }

    static func deliveredInput(_ context: TurnContext) -> String {
        (context.innerStream + [context.systemPrompt, context.turnVolatileBlock].compactMap { $0 }).joined(separator: "\n\n")
    }

    func pendingInstructionDelivery(in context: TurnContext, sessionID: String?, openingBody: JSONValue?) throws -> (@Sendable () async throws -> Void)? {
        guard let dataRoot = remPinsDataRoot else { return nil }
        let input = Self.deliveredInput(context)
        let position = openingBody.flatMap { reading -> JSONValue? in
            guard let anchor = reading.objectValue?["anchor"]?.stringValue, input.components(separatedBy: "\n").contains(anchor) else { return nil }
            return reading
        }
        let note = try ChatUpdateNote.pendingNote(dataRoot: dataRoot).flatMap { input.contains($0) ? $0 : nil }
        let directive = try sessionID.flatMap {
            try ChatSessionDirective.pendingDirective(dataRoot: dataRoot, sessionID: $0)
        }.flatMap { input.contains($0) ? $0 : nil }
        let voice = try FirstConversationPersonaProgression.pendingVoiceDirective(dataRoot: dataRoot, sessionID: sessionID)
            .flatMap { input.contains($0) ? $0 : nil }
        let body = context.bodyFelt.flatMap { input.contains($0.line) ? $0 : nil }
        let eyeID = context.userEye.flatMap { $0.sessionID == sessionID && input.contains($0.line) ? $0.id : nil }
        guard note != nil || directive != nil || voice != nil || body != nil || eyeID != nil || position != nil else { return nil }
        return { [bodyField] in
            if let position, let sessionID { await bodyField?.accepted(position, root: dataRoot, session: sessionID) }
            if let body { await settle { BodyFelt.markSaid(body) } }
            guard note != nil || directive != nil || voice != nil || eyeID != nil else { return }
            do {
            if let note {
                try ChatUpdateNote.markDelivered(dataRoot: dataRoot, expectedNote: note)
            }
            if let directive, let sessionID {
                try ChatSessionDirective.markDelivered(dataRoot: dataRoot, sessionID: sessionID, expectedDirective: directive)
            }
            if let voice, let sessionID {
                try FirstConversationPersonaProgression.markVoiceDirectiveDelivered(
                    dataRoot: dataRoot, sessionID: sessionID, expectedDirective: voice)
            }
            if let eyeID, let sessionID { try UserEye.markDelivered(dataRoot: dataRoot, sessionID: sessionID, id: eyeID) }
            RepairOwed.settle(dataRoot, operation: "turn.instructions.delivered:" + (sessionID ?? "update"), evidence: .init(source: "context",
                id: sessionID ?? "update_note"))
            } catch {
                let words = """
                    The provider accepted this turn's instructions, but their delivery stamp could not be saved: \(error.localizedDescription). \
                    Repair the instruction store before consuming them again.
                    """
                RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .run, operation: "turn.instructions.delivered:" + (sessionID ?? "update"),
                    owner: "context", words: words)
                throw ToolFailureError(words, effects: .occurred, owner: "context", code: "instruction_delivery_stamp_failed", recovery: .repair)
            }
        }
    }

    private func renderRuntimeContext(
        surface: String,
        modelId: String,
        providerId: String?,
        factIndex: Int,
        contacts: JSONValue
    ) async -> (report: String, input: JSONValue)? {
        let model = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }
        let normalizedSurface = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        let surfaceName = normalizedSurface.isEmpty ? "chat" : normalizedSurface
        let provider = providerId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerName: String
        if let provider, !provider.isEmpty { providerName = provider }
        else { providerName = "unavailable (this turn has no admitted provider identity)" }
        let defaults = UserDefaults.standard
        let viewMode = surfaceName != "chat" ? nil
            : defaults.string(forKey: "nativeagent.viewMode")
        var report = Self.renderRuntimeContext(surface: surfaceName, provider: providerName, model: model)
        if surfaceName == "ios", let dataRoot = remPinsDataRoot { report += "\n" + PhoneSenseHistory.inHand(dataRoot) }
        return (report,
                .object(["view_mode": viewMode.map(JSONValue.string) ?? .null, "contacts": contacts,
                         "fact_index": .int(Int64(factIndex))]))
    }

    private nonisolated static func currentTurnContacts(dataRoot: URL?, turn: Turn) -> ContactFacts {
        guard let dataRoot else {
            return .unavailable("No contact data root was supplied.")
        }
        do {
            return .available(try AgentPeerStore(dataRoot: dataRoot).contactSummaries(turn: turn))
        } catch {
            return .unavailable("Contact storage could not be read.")
        }
    }

    nonisolated static func contextByAppendingRuntimeContext(
        _ context: TurnContext,
        runtimeContext: String
    ) -> TurnContext {
        let trimmed = runtimeContext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return context }
        var copy = context
        copy.turnReach.facts.append(trimmed)
        return copy
    }

    nonisolated static func readTurnClock(now: Date, quietHours: TurnQuietHoursWindow?) -> TurnClockReading {
        let zone = TimeZone.current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let active = quietHours.flatMap { $0.contains(hour: calendar.component(.hour, from: now)) ? $0 : nil }
        return (now, zone, active)
    }

    private nonisolated static func renderClockContext(_ clock: TurnClockReading, dataRoot: URL? = nil) -> String {
        let (now, localTimeZone, activeQuietHours) = clock
        let local = formatClockDate(now, timeZone: localTimeZone)
        var line = "Local time: \(local) (\(localTimeZone.identifier))."
        if let dataRoot {
            do {
                if let move = try OneClock.zoneMove(dataRoot: dataRoot, now: now, zone: localTimeZone) {
                    func name(_ zone: TimeZone) -> String {
                        zone.localizedName(for: .generic, locale: Locale(identifier: "en_US")) ?? zone.identifier
                    }
                    let at = DateFormatter()
                    at.locale = Locale(identifier: "en_US_POSIX")
                    at.timeZone = localTimeZone
                    at.dateFormat = "h:mm a"
                    line += " The Mac's clock moved from \(name(move.from)) to \(name(localTimeZone)) at \(at.string(from: move.at)); "
                        + "times from before then were \(name(move.from))."
                }
            } catch {
                line += " The Mac's time-zone history is unavailable. Check clock/zone.json and /etc/localtime."
            }
        }
        if let activeQuietHours {
            line += " Quiet hours: \(formatHour(activeQuietHours.startHour))–\(formatHour(activeQuietHours.endHour)) local."
        }
        return line
    }

    nonisolated static func renderRuntimeContext(
        surface: String,
        provider: String,
        model: String
    ) -> String {
        "Current runtime: surface=\(surface); provider=\(provider); model=\(model). "
            + "What I should know and don't, I look up first with chat.search, memory.recall, desk.read or context.expand, "
            + "and only then say what I could not find."
    }

    private nonisolated static func formatClockDate(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a zzz"
        return formatter.string(from: date)
    }

    private nonisolated static func formatHour(_ hour: Int) -> String {
        let normalized = ((hour % 24) + 24) % 24
        let suffix = normalized < 12 ? "AM" : "PM"
        let display = normalized % 12 == 0 ? 12 : normalized % 12
        return "\(display):00 \(suffix)"
    }
}
