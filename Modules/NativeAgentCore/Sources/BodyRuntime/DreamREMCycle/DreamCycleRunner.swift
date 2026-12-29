import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
import DeskCore
import SenseCore
// Blueprint: | `DreamCycleRunner.swift` | Reserve dream work, gather evidence, publish diary rows and settle effects |


public actor DreamCycleRunner {
    static let stopPendingWords = "dream delivery remains pending after Stop"

    let dataRoot: URL
    private let personaRoot: URL
    private let llm: any LLMClient
    private let now: @Sendable () -> Date
    private static let recencyWindow: TimeInterval = 24 * 60 * 60
    private let memoryDeltaProvider: DreamMemoryDeltaProvider
    private let surpriseProvider: DreamSurpriseProvider
    private let feltSummaryProvider: DreamFeltSummaryProvider
    private let careNightProvider: DreamCareNightProvider
    let mindEpoch: @Sendable () async -> UInt64
    let receiptSink: DreamReceiptSink
    private let datedMoodSink: DreamDatedMoodSink?
    private let gate: DreamREMGatePolicy?
    let fm = FileManager.default

    private static let feltCharBudget: Int = 600
    public static let studioCitationReceiptKind = "dream.studio_citation"

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        personaRoot: URL? = nil,
        llm: any LLMClient,
        memoryDeltaProvider: @escaping DreamMemoryDeltaProvider = { _ in .nothing },
        surpriseProvider: @escaping DreamSurpriseProvider = { _, _ in ("", "") },
        feltSummaryProvider: @escaping DreamFeltSummaryProvider = { nil },
        careNightProvider: @escaping DreamCareNightProvider = { _, _ in throw PersistenceCoreError.ioFailure("care night evidence provider is unavailable") },
        receiptSink: @escaping DreamReceiptSink = { _, _, _ in throw PersistenceCoreError.ioFailure("dream receipt delivery is unavailable") },
        datedMoodSink: DreamDatedMoodSink? = nil,
        mindEpoch: @escaping @Sendable () async -> UInt64,
        gate: DreamREMGatePolicy? = nil,
        now: @Sendable @escaping () -> Date = { Date() }
    ) {
        self.dataRoot = dataRoot
        self.personaRoot = personaRoot
            ?? PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        self.llm = llm
        self.memoryDeltaProvider = memoryDeltaProvider
        self.surpriseProvider = surpriseProvider
        self.feltSummaryProvider = feltSummaryProvider
        self.careNightProvider = careNightProvider
        self.receiptSink = receiptSink
        self.datedMoodSink = datedMoodSink
        self.mindEpoch = mindEpoch
        self.gate = gate
        self.now = now
    }

    public func runNightlyDreamCycle(
        trigger: DreamTrigger = .schedule,
        preview: Bool = false,
        delivery: DreamEffectSink? = nil,
        parent: Turn? = nil,
        beganAt: Date = Date(),
        night: DreamNightShare? = nil
    ) async throws -> DreamReport {
        if try !isDreamEnabled() {
            return DreamReport(disabled: true, trigger: trigger)
        }

        let diaryDir = dataRoot.appendingPathComponent("dream_diary", isDirectory: true)
        let dateKey = DreamREMSchedule.todayKey(now: beganAt)

        let reservation: DreamRunReservation?
        if preview {
            reservation = nil
        } else {
            do {
                try fm.createDirectory(at: diaryDir, withIntermediateDirectories: true)
                reservation = try DreamRunReservation.acquire(
                    at: diaryDir.appendingPathComponent(".dream_run.lock"))
            } catch {
                return DreamReport(errors: ["dream reservation error: \(error)"], trigger: trigger)
            }
            guard reservation != nil else {
                return DreamReport(trigger: trigger, skipReason: "already_running")
            }
        }
        defer { reservation?.release() }

        var report = DreamReport(trigger: trigger)
        let epoch = preview ? nil : await mindEpoch()
        var prior: DreamRetryProgress?
        var presented: Set<String> = []
        if !preview {
            let pending = await retryPendingWork(delivery: delivery)
            report.effectsSettled = pending.settled
            report.lessonsSaved = pending.lessonsSaved
            report.sections = pending.sections
            report.errors += pending.errors.map { $0.words }
            prior = pending
            report.busy = pending.busy.values.sorted()
            presented = night.flatMap { pending.presented[$0.id] } ?? []
            guard !pending.publicationUnavailable, !Task.isCancelled else { return report }
        }
        do {
            guard let work = try await prepareNightlyDream(&report, epoch: epoch, parent: parent, dateKey: dateKey,
                beganAt: beganAt, night: night, presented: presented), let prior else { return report }
            return await publishNightlyDream(report, work: work, delivery: delivery, prior: prior)
        } catch is CancellationError where !preview {
            report.errors.append(Self.stopPendingWords)
            return report
        } catch where !report.sections.isEmpty {
            report.errors.append(String(describing: error))
            return report
        }
    }

    private func prepareNightlyDream(_ report: inout DreamReport, epoch: UInt64?, parent: Turn?, dateKey: String, beganAt: Date,
                                     night: DreamNightShare?, presented: Set<String>) async throws
        -> DreamPendingWork? {
        let preview = epoch == nil
        let diary = DreamDiary(dataRoot: dataRoot)
        guard let pass = await readPass(diary, night: night, beganAt: beganAt, report: &report),
              let material = try await dreamMaterial(pass, dateKey: dateKey, preview: preview, presented: presented, report: &report),
              let (payload, prose, previousDiary) = try await readDream(material, sources: pass.gathered.sources,
                diary: diary, dateKey: dateKey, preview: preview, parent: parent, report: &report) else { return nil }
        report.droppedOptionalItems = payload.drops.total
        if var care = material.careNight {
            care.answers = payload.cares
            care.source = "dream_diary/\(dateKey).md"
            care.merges = payload.careMerges
            care.mergesMalformed = payload.drops.mergesMalformed
            care.traits = payload.traits
            care.story = payload.story
            care.people = payload.people
            report.careNight = care
        }
        guard let epoch else {
            report.preview = .object(["title": .string(payload.title), "summary": .string(payload.summary),
                "mood": .string(payload.mood), "affect": payload.affect.map(JSONValue.double) ?? .null,
                "careAnswers": .array(payload.cares.map(JSONValue.string)),
                "droppedOptionalItems": .int(Int64(payload.drops.total)),
                "lessonsNotRecorded": .int(Int64(payload.lessons.count)), "date": .string(dateKey),
                "consumedThroughUnchanged": .string(NativeTimestampFormat.fractionalZulu(material.newestIncluded))])
            return nil
        }
        return captureDream(payload, prose: prose, previousDiary: previousDiary, material: material, pass: pass,
            report: report, dateKey: dateKey, night: night?.id, epoch: epoch)
    }

    private typealias NightPass = (gathered: Reading, weight: Double, began: Date, mark: Date, exchangesSince: Double,
        memoryMark: Int64, materialSince: Date, materialThrough: Date)

    private func readPass(_ diary: DreamDiary, night: DreamNightShare?, beganAt: Date, report: inout DreamReport) async -> NightPass? {
        let mark: Date
        let materialMark: Date?
        let memoryMark: Int64
        let exchangesSince: Double
        do {
            let cutoff = try await diary.readCutoff()
            mark = cutoff?.lastDreamedAt ?? now().addingTimeInterval(-Self.recencyWindow)
            exchangesSince = cutoff?.exchangesSince ?? mark.timeIntervalSince1970
            materialMark = cutoff?.materialThrough
            memoryMark = cutoff?.memoriesThrough ?? 0
        } catch {
            report.errors.append("The dream boundary could not be read (\(error)). Repair it before retrying.")
            return nil
        }
        let began = now()
        let gathered: Reading
        do {
            gathered = try await gather(night?.messages ?? NightMessages(), since: exchangesSince, through: beganAt)
        } catch {
            let message = "transcript read failed; dream will retry: \(error)"
            report.errors.append(message)
            FileHandle.standardError.write(Data("DreamCycleRunner: \(message)\n".utf8))
            return nil
        }
        if gathered.remaining == 0 { report.errors += gathered.gaps }
        let messages = gathered.messages, newest = gathered.newest
        let remaining = gathered.remaining, moreMessagesRemain = remaining > 0
        report.moreMessagesRemain = moreMessagesRemain
        let weight: Double
        if let night {
            let total = night.total ?? messages.count + remaining
            let counted = min(messages.count, max(0, total - night.covered))
            report.nightTotal = total
            report.nightCovered = counted
            weight = total > 0 ? Double(counted) / Double(total) : 1
            guard weight > 0 else {
                report.skipReason = "night_spent"
                return nil
            }
        } else { weight = 1 }
        report.sessionsProcessed = Set(messages.map { $0.sessionId }).count

        let materialSince = max(mark, materialMark ?? mark)
        let materialThrough = moreMessagesRemain ? max(materialSince, newest ?? began) : began
        return (gathered, weight, began, mark, exchangesSince, memoryMark, materialSince, materialThrough)
    }

    private typealias DreamMaterial = (system: String, evidence: [String: String], surprises: String, meetings: String,
        known: [KnowHow.Shown], goals: [QuietGoals.Shown], careNight: CognitiveCareNight?, citedStudioEntryIDs: [String],
        newestIncluded: Date, feltSummary: String?, memoriesThrough: Int64?, presentedMarks: [String])

    private func dreamMaterial(_ pass: NightPass, dateKey: String, preview: Bool, presented: Set<String>,
                               report: inout DreamReport) async throws -> DreamMaterial? {
        let messages = pass.gathered.messages
        let memories: DreamMemoryReading
        do {
            memories = try await memoryDeltaProvider(pass.memoryMark)
        } catch let stopped as CancellationError where !preview {
            throw stopped
        } catch {
            report.errors.append("memory context read failed: \(error)")
            return nil
        }
        let surprises: String, meetings: String
        let known: [KnowHow.Shown]
        do {
            let material = try await surpriseProvider(pass.materialSince, pass.materialThrough)
            surprises = String(DreamPart.redact(material.surprises.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(2_400))
            if messages.isEmpty, memories.entries.isEmpty, surprises.isEmpty {
                report.skipReason = "no_new_material"
                return nil
            }
            meetings = material.meetings
            known = try await KnowHow.dreamt(on: surprises + "\n" + meetings, through: pass.materialThrough, dataRoot: dataRoot)
        } catch let stopped as CancellationError where !preview {
            throw stopped
        } catch {
            report.errors.append("surprise context read failed: \(error)")
            return nil
        }
        let quietGoals: [QuietGoals.Shown]
        do { quietGoals = try await QuietGoals.shown(at: pass.began, dataRoot: dataRoot) }
        catch let stopped as CancellationError where !preview { throw stopped }
        catch {
            report.errors.append("quiet goals read failed: \(error)")
            return nil
        }
        guard let newestIncluded = pass.gathered.newest ?? (messages.isEmpty ? pass.mark : nil) else {
            report.errors.append("message context had no high-water timestamp")
            return nil
        }

        let personaDocs = try await readDreamPersonaDocs(
            dataRoot: dataRoot, personaRoot: personaRoot, surface: "dream", preview: preview
        )
        let feltDay: (text: String, studioEntryIDs: [String])?
        do {
            feltDay = try await feltSummaryProvider()
        } catch let stopped as CancellationError where !preview {
            throw stopped
        } catch {
            report.errors.append("felt context read failed: \(error)")
            return nil
        }
        let careNight: CognitiveCareNight?
        let presentedMarks: [String]
        do {
            careNight = try await careNightProvider(!preview, presented)
            presentedMarks = try careNight?.clusterMarks() ?? []
        }
        catch let stopped as CancellationError where !preview { throw stopped }
        catch {
            report.errors.append("care night evidence unavailable; cutoff unchanged: \(error)")
            return nil
        }
        let feltSummary = feltDay?.text
        let dreamSystem = try Self.dreamSystemPrompt(persona: personaDocs.prompt, taught: !surprises.isEmpty || !meetings.isEmpty, knowing: !known.isEmpty,
                                                     quietGoals: !quietGoals.isEmpty)
        let evidence = Self.dreamEvidence(dateKey: dateKey, messages: messages, memories: memories.text,
            feltSummary: feltSummary, surprises: surprises, meetings: meetings, known: known.map(\.line), goals: quietGoals.map(\.line),
            careBlock: careNight?.block ?? "")
        let feltEvidence = evidence["felt"] ?? ""
        let citedStudioEntryIDs = (feltDay?.studioEntryIDs ?? []).filter {
            feltEvidence.contains("(studio entry \($0))")
        }
        return (dreamSystem, evidence, surprises, meetings, known, quietGoals, careNight, citedStudioEntryIDs,
            newestIncluded, feltSummary, memories.reached, presentedMarks)
    }

    private func readDream(_ material: DreamMaterial, sources messageSources: [DreamSourceRef], diary: DreamDiary,
                           dateKey: String, preview: Bool, parent: Turn?, report: inout DreamReport) async throws -> (DreamPayload, String, Data?)? {
        let citedStudioEntryIDs = material.citedStudioEntryIDs
        let llm = self.llm
        let sessionCount = report.sessionsProcessed
        let previousDiary: Data?
        if !preview {
            do { previousDiary = try await diary.heldText(dateKey) }
            catch {
                report.errors.append("diary snapshot error: \(error)")
                return nil
            }
        } else { previousDiary = nil }
        let addsSection = previousDiary != nil
        let clock = now
        let required = ["world", "memories", "cares", "surprises"] + (citedStudioEntryIDs.isEmpty ? [] : ["felt"])
        let part = DreamPart(mode: .dream, evidence: material.evidence, required: required, preview: preview) { prompt in
            func complete(_ prompt: String) async throws -> String {
                let turn = parent?.with(\.admission, parent?.modelSurface == "dream" ? parent?.admission : nil).with(\.providerChoice, nil)
                    .with(\.tokenBudget, nil)
                var call = LLMCall(turn: turn, surface: "dream", purpose: "dream")
                call.session = nil
                call.preview = preview
                return try await llm.complete(prompt: prompt, system: material.system, model: nil, tools: nil, call: call)
            }
            let raw = try await complete(prompt)
            let completion: DreamPayload
            do {
                completion = try (try? JSONDecoder().decode(DreamPayload.self, from: Data(raw.utf8)))
                    ?? JSONValue.decodeCompletion(raw, as: DreamPayload.self)
            }
            catch {
                try Task.checkCancellation()
                let fault = String(DreamPart.redact(String(describing: error)).prefix(300))
                let request = prompt + "\n\nYour last reply could not be read (\(fault)). Return one JSON object with the required fields."
                let revised = try await complete(request)
                do { completion = try JSONValue.decodeCompletion(revised, as: DreamPayload.self) }
                catch {
                    throw PartCallError(code: "bad_dream_policy",
                        message: "Dream could not decode the second reply: " + DreamPart.redact(String(describing: error)))
                }
            }
            return (.object(completion.retainedFields), .dreamDrops(completion.drops))
        } validate: { value, reading in
            var payload = try JSONDecoder().decode(DreamPayload.self, from: value.serializedData(pretty: false))
            if case .dreamDrops(let original)? = reading {
                payload.drops.total += original.total
                payload.drops.mergesMalformed += original.mergesMalformed
            }
            payload.bindCares(to: material.careNight)
            payload.bindLessons(to: material.surprises + "\n" + material.meetings, known: material.known)
            payload.bindGoals(to: material.goals)
            let heading = addsSection ? DreamNight.againHeading + Self.sectionStamp(clock()) : DreamNight.firstHeading + dateKey
            let diaryBody = Self.renderDreamBody(sessionCount: sessionCount, payload: payload,
                studioEntryIDs: citedStudioEntryIDs)
            let prose = try Self.renderCombinedEntry(heading: heading, body: diaryBody, claims: payload.claims,
                sources: messageSources)
            return .dream(payload, prose: prose)
        }
        do {
            guard case .dream(let reading, let body) = try await part.read(root: dataRoot, parent: parent) else {
                throw DreamREMCycleError.underlying("The dream cycle returned a reading for the wrong mode.")
            }
            return (reading, body, previousDiary)
        } catch let stopped as CancellationError where !preview {
            throw stopped
        } catch {
            report.errors.append("Dream policy failed: \(DreamPart.redact(error.localizedDescription))")
            report.repair = (error as? ProviderFailure.Diagnostic)?.repair?.remedy()
            return nil
        }
    }

    private func captureDream(_ payload: DreamPayload, prose: String, previousDiary: Data?, material: DreamMaterial,
                              pass: NightPass, report: DreamReport, dateKey: String, night: UUID?, epoch: UInt64) -> DreamPendingWork {
        let citedSources = Set(DreamEntryProvenance.readClaims(in: prose)
            .flatMap { $0.claims.flatMap(\.provenance.sourceRefs) })
        var reflectionMaterial = pass.gathered.material.filter { citedSources.contains($0.key) }
        reflectionMaterial["dream_diary/\(dateKey).md"] = CognitiveReflectionCause(
            text: prose, sourcePeerIds: [], sourceRefs: citedSources.sorted())
        var work = DreamPendingWork(id: UUID(), mindEpoch: epoch, date: dateKey, trigger: report.trigger, force: false,
            sessionsProcessed: report.sessionsProcessed, sourcePeerIds: [],
            lessons: payload.lessons, goals: payload.goals, reflection: reflectionMaterial, care: report.careNight,
            affect: payload.affect, studioEntries: material.citedStudioEntryIDs,
            completion: .init(occurredAt: now(), feltSummary: material.feltSummary, droppedOptionalItems: payload.drops.total),
            completedSteps: [:], night: night, weight: pass.weight, presented: material.presentedMarks)
        if report.careNight == nil {
            work.finish("care", result: "skipped: inner life off")
            OrganJudge.beatOff("care_night", because: "inner life is off")
        }
        if payload.affect == nil { work.finish("mood", result: "skipped: no affect judgment") }
        let markdown = prose + "\n" + work.identityMarker + "\n"
        let entry: Data
        if let previousDiary { entry = previousDiary + Data(("\n" + markdown).utf8) }
        else { entry = Data(markdown.utf8) }
        let dreamt = DreamReport.Dreamt(title: payload.title, summary: payload.summary, mood: payload.mood)
        work.publication = .init(entry: entry, previousDiary: previousDiary, consumedThrough: material.newestIncluded,
            materialThrough: pass.materialThrough, memoriesThrough: material.memoriesThrough, exchangesSince: pass.exchangesSince,
            exchanges: pass.gathered.revisions, dreamt: dreamt)
        return work
    }

    private func publishNightlyDream(_ initial: DreamReport, work: DreamPendingWork, delivery: DreamEffectSink?,
                                     prior: DreamRetryProgress) async -> DreamReport {
        var report = initial
        let saved = await settle { await self.commitDream(work) }
        report.sections += saved.sections
        report.errors += saved.errors
        guard saved.errors.isEmpty else { return report }
        report.advanced = true
        let pending = await retryPendingWork(delivery: delivery, prior: prior)
        report.effectsSettled += pending.settled
        report.lessonsSaved += pending.lessonsSaved
        report.sections += pending.sections
        report.errors.replaceSubrange(0..<prior.errors.count,
            with: prior.errors.filter { !pending.revisited.contains($0.journal) }.map { $0.words })
        report.errors += pending.errors.map { $0.words }
        report.busy = pending.busy.values.sorted()
        return report
    }

    private func commitDream(_ captured: DreamPendingWork) async -> (sections: [DreamDiary.Section], errors: [String]) {
        var work = captured
        do { try work.save(in: dataRoot) }
        catch { return ([], ["returned dream work could not be saved: \(error)"]) }
        let progress = DreamRetryProgress()
        do { try await publishPendingDream(&work, progress: progress) }
        catch {
            let stage = progress.sections.isEmpty ? "publication" : "delivery"
            return (progress.sections, ["dream \(stage) remains owed in its work journal: \(error)"])
        }
        return (progress.sections, [])
    }

    @discardableResult
    func integrateMood(
        affect: Double?,
        dateKey: String,
        dreamId: UUID,
        weight: Double,
        epoch: UInt64
    ) async throws -> String? {
        guard let affect else { return nil }
        guard let datedMoodSink else {
            throw PersistenceCoreError.ioFailure("mood delivery for \(dateKey) is unavailable; the saved judgment remains pending")
        }
        switch try await datedMoodSink(affect, dateKey, dreamId, weight, epoch) {
        case .done: break
        case .skipped(let reason): return reason
        case .reflection:
            throw PersistenceCoreError.ioFailure("mood delivery returned a reflection instead of effect acknowledgment")
        }
        return nil
    }


    private func isDreamEnabled() throws -> Bool {
        if let gate { return gate.dreamEnabled }
        return try DreamREMGatePolicy(policy: TrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked()).dreamEnabled
    }


    private static func dreamEvidence(
        dateKey: String,
        messages: [(sessionId: String, role: String, content: String, source: String?)],
        memories: String,
        feltSummary: String?,
        surprises: String,
        meetings: String,
        known: [String],
        goals: [String],
        careBlock: String
    ) -> [String: String] {
        var convLines: [String] = []
        for m in messages {
            convLines.append(EvidenceFrame.framed("[\(m.role) | \(m.source ?? "source unavailable")]", m.content))
        }

        let felt = feltSummary.map(DreamPart.redact)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ["night": dateKey, "world": convLines.joined(), "memories": EvidenceFrame.quoted(memories),
            "felt": EvidenceFrame.quoted(String(felt.prefix(Self.feltCharBudget))), "surprises": EvidenceFrame.quoted(surprises)
                + (meetings.isEmpty ? "" : EvidenceFrame.framed("What the asks I met took, and what came next", meetings))
                + (known.isEmpty ? "" : EvidenceFrame.framed("What I already know about these acts, each with its id", known.joined(separator: "\n"))),
            "goals": goals.isEmpty ? "" : EvidenceFrame.framed("Goals I keep that nothing has touched in weeks, each with its id", goals.joined(separator: "\n")),
            "cares": DreamPart.redact(careBlock)]
    }

    fileprivate static func dreamSystemPrompt(persona: String, taught: Bool, knowing: Bool, quietGoals: Bool) throws -> String {
        let replaces = try knowing ? completionPolicy("nightly-dream", section: "lesson-replaces") : ""
        let lessons = try taught ? completionPolicy("nightly-dream", section: "lessons", arguments: [replaces]) : ""
        let goals = try quietGoals ? completionPolicy("nightly-dream", section: "goals") : ""
        return try completionPolicy("nightly-dream", section: "system", arguments: [persona, lessons + goals])
    }

    static func studioCitationLine(_ entryIDs: [String]) -> String {
        guard !entryIDs.isEmpty else { return "" }
        let refs = entryIDs.map { "(studio entry \($0))" }.joined(separator: " ")
        return "_Felt from: \(refs)_\n\n"
    }

    static func sectionStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = DreamREMSchedule.localCalendar()
        formatter.timeZone = formatter.calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func renderDreamBody(
        sessionCount: Int,
        payload: DreamPayload,
        studioEntryIDs: [String]
    ) -> String {
        var out = "**\(payload.title)**\n\n"
        out += "\(payload.summary)\n\n"
        out += "_Mood: \(payload.mood)_\n\n"
        if let affect = payload.affect { out += "_Affect: \(affect)_\n\n" }
        out += Self.studioCitationLine(studioEntryIDs)
        if !payload.emergingThemes.isEmpty {
            out += "**Emerging themes:**\n"
            for theme in payload.emergingThemes { out += "- \(theme)\n" }
            out += "\n"
        }
        if !payload.surprisingMoments.isEmpty {
            out += "**Surprising moments:**\n"
            for moment in payload.surprisingMoments { out += "- \(moment)\n" }
            out += "\n"
        }
        if !payload.lessons.isEmpty {
            out += "**What I learned:**\n"
            for lesson in payload.lessons { out += lesson.diaryLine }
            out += "\n"
        }
        let convNote = sessionCount == 1 ? "1 conversation" : "\(sessionCount) conversations"
        out += "_(woven from \(convNote))_\n"
        return out
    }

    private static func renderCombinedEntry(heading: String, body: String, claims: [DreamClaim],
                                            sources: [DreamSourceRef]) throws -> String {
        var out = "\(heading)\n\n" + body
        var dropped: [String] = []
        let bound = try DreamEntryProvenance.renderBlock(claims, content: out, sources: sources, dropped: &dropped)
        if !dropped.isEmpty {
            let diagnostic = "_(\(dropped.count == 1 ? "1 claim" : "\(dropped.count) claims") left without sources: \(dropped.joined(separator: "; ")))_"
            out += DreamPart.redact(diagnostic) + "\n"
        }
        try DreamEntryProvenance.checkProse(out)
        out += try DreamEntryProvenance.peerBlock([])
        out += bound
        return out
    }

}
