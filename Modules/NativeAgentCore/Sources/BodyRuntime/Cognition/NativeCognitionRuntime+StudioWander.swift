import MindCore
import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `NativeCognitionRuntime+StudioWander.swift` | The hour's presence opportunity, material and wondering inside its ordinary thought |

public struct HourOpportunity: Codable, Sendable {
    public let words: String
    let cares: [UUID]
    let generation: UInt64
}

extension NativeCognitionRuntime {
    func senseHour(_ edge: Experience? = nil) async {
        while let held = sourceWakes.hourReading {
            await held.park()
            if Task.isCancelled { return }
        }
        let held = ScopedWaiter()
        sourceWakes.hourReading = held
        defer {
            sourceWakes.hourReading = nil
            held.resume()
        }
        guard !isAdmissionClosed, !Task.isCancelled, mindStarted,
              Self.studioWanderInstallationNow(dataRoot: dataRoot).isInstalled,
              let presence = PersonPresence.read(dataRoot: dataRoot, now: now()).transition, !presence.here else { return }
        do {
            let at = now(), calendar = Calendar.current
            if let edge {
                guard let edgeAt = NativeTimestampFormat.parseISO8601FractionalFirst(edge.at) else { throw CocoaError(.coderReadCorrupt) }
                guard calendar.isDate(edgeAt, inSameDayAs: at) else { return }
            }
            guard let hour = calendar.dateInterval(of: .hour, for: at) else { throw CocoaError(.coderReadCorrupt) }
            let rest = try await restReading(at: at)
            guard let share = rest.objectValue?["activeShare"]?.numberValue(coercingStrings: false, finiteOnly: true), share >= 0.5 else { return }
            let once = "hour:\(Int(hour.start.timeIntervalSince1970))"
            let store = ExperienceStore.at(dataRoot)
            let offered = try await store.experience(Happening.id(once: once))
            if offered != nil, try await store.experience(Happening.id(once: once + ":alone")) != nil { return }
            let body = await organismSnapshot()
            let curiosity: JSONValue = body.enabled ? .double(body.chemicalState.curiosity) : .null
            let away = Int64(presence.since.timeIntervalSince1970.rounded(.down))
            var facts: [String: JSONValue] = ["rest": rest, "curiosity": curiosity, "awaySince": .int(away)]
            if let edge { facts["edge"] = .string(edge.id) }
            if let offered, try !Self.hourMatures(offered, rest: rest, curiosity: curiosity, awaySince: away) { return }
            let shows = try JSONValue.object(facts).serialize(pretty: false)
            guard !isAdmissionClosed, !Task.isCancelled,
                  Self.studioWanderInstallationNow(dataRoot: dataRoot).isInstalled,
                  let current = PersonPresence.read(dataRoot: dataRoot, now: now()).transition,
                  !current.here, current.since == presence.since,
                  calendar.dateInterval(of: .hour, for: now())?.start == hour.start else { return }
            let happening = Happening(.`self`, subject: "hour", door: "sense:hour", who: "self",
                words: "The user is away during their active hours. This time is mine, with nothing asked of it.",
                once: offered == nil ? once : once + ":alone", shows: shows, matures: offered?.id)
            await Attention.post(happening, dataRoot: dataRoot).value
            if try await store.experience(happening.id) != nil {
                RepairOwed.settle(dataRoot, operation: "attention.hour", evidence: .init(source: "happening", id: happening.id))
            }
        } catch is CancellationError {
            return
        } catch {
            RepairOwed.owe(dataRoot, id: "hour", kind: .act, operation: "attention.hour", owner: "hour",
                words: error.localizedDescription, lever: "Repair the named hour evidence; no opportunity was inferred from its absence.")
        }
    }

    static func hourMatures(_ offered: Experience, rest: JSONValue, curiosity: JSONValue, awaySince: Int64) throws -> Bool {
        guard let shows = offered.happening?.shows, let was = try JSONValue.parse(Data(shows.utf8)).objectValue,
              let since = was["awaySince"]?.numberValue(coercingStrings: false, finiteOnly: true), Double(awaySince) <= since,
              let minutes = rest.objectValue?["awayMinutes"]?.numberValue(coercingStrings: false, finiteOnly: true), minutes >= 30
        else { return false }
        let before = was["rest"]?.objectValue?["awayMinutes"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0
        let rose = (curiosity.numberValue(coercingStrings: false, finiteOnly: true) ?? 0)
            > (was["curiosity"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0)
        return before < 30 || rose
    }

    static func hourAlone(_ happenings: [Experience], dataRoot: URL, at: Date) throws -> Bool {
        guard let presence = PersonPresence.read(dataRoot: dataRoot, now: at).transition, !presence.here else { return false }
        guard let latest = happenings.last(where: { $0.happening?.subject == "hour" && $0.happening?.door == "sense:hour" }),
              let shows = latest.happening?.shows,
              let since = try JSONValue.parse(Data(shows.utf8)).objectValue?["awaySince"]?.numberValue(coercingStrings: false, finiteOnly: true)
        else { return true }
        return presence.since.timeIntervalSince1970.rounded(.down) <= since
    }

    public static func studioWanderIsInstalled(dataRoot: URL) async -> Bool {
        studioWanderInstallationNow(dataRoot: dataRoot).isInstalled
    }

    static func studioWanderInstallationNow(dataRoot: URL) -> StudioWanderLane.Installation {
        StudioWanderLane.resolveInstallation(
            enabled: UserDefaults.standard.object(forKey: StudioWanderLane.enabledDefaultsKey) as? Bool,
            forcedNeutral: NativeAgentPublicSafety.shouldForceNeutralOrganism(dataRoot: dataRoot),
            subconsciousEnabled: innerLifeIsOn(defaults: .standard))
    }

    public func hourOpportunity() async throws -> HourOpportunity {
        let (material, failures, cares, generation) = await composeStudioWanderMaterial()
        var words = try StudioWanderLane.prompt(material)
        if !failures.isEmpty { words += "\n\nUnread sources:\n" + failures.map { "- " + $0 }.joined(separator: "\n") }
        return HourOpportunity(words: words, cares: cares, generation: generation)
    }

    func hourInvitations() async -> (lines: String, unread: [String]) {
        let read = await studioInvitations()
        let lines = read.lines.prefix(StudioWanderLane.Material.bulletLimit)
            .map { String($0.prefix(StudioWanderLane.Material.bulletCharacterLimit)) }
        return (lines.joined(separator: "\n"), read.sourceFailures)
    }

    public func keepHourWondering(_ output: String, opportunity: HourOpportunity, thought: String, steeredBy: [String]) async throws -> Bool {
        guard let question = Self.studioWanderQuestion(output) else { return false }
        let (asked, continuing) = Self.studioWanderContinuing(question, offered: opportunity.cares)
        guard try await substrate.noteHourWondering(asked, continuing: continuing,
            generation: opportunity.generation, source: thought, steeredBy: steeredBy) else {
            guard steeredBy.isEmpty else { return false }
            throw CognitiveCareNotSaved(detail: "the hour's care generation is no longer current")
        }
        return true
    }

    static func studioWanderQuestion(_ output: String) -> String? {
        output.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces) }
            .last { $0.lowercased().hasPrefix("still wondering:") }
            .map { String($0.dropFirst("still wondering:".count)).trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : String($0.prefix(240)) }
    }

    static func studioWanderContinuing(_ question: String, offered: [UUID]) -> (question: String, care: UUID?) {
        guard question.hasPrefix("[w"), let close = question.firstIndex(of: "]"),
              let number = Int(question[question.index(question.startIndex, offsetBy: 2)..<close]),
              number > 0,
              offered.indices.contains(number - 1) else { return (question, nil) }
        let rest = question[question.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return (rest.isEmpty ? question : rest, offered[number - 1])
    }

    private func composeStudioWanderMaterial() async -> (
        material: StudioWanderLane.Material, sourceFailures: [String], offeredCares: [UUID], careGeneration: UInt64
    ) {
        let store = StudioStore(dataRoot: dataRoot)
        let (cares, careGeneration) = await substrate.caresForHour()
        let invited = await studioInvitations()
        var sourceFailures = invited.sourceFailures

        let journal: [StudioJournalEntry]
        do {
            let read = try await store.readJournal()
            journal = read.entries
            sourceFailures += read.holes.map { "studio journal: \($0)" }
        } catch {
            journal = []
            sourceFailures.append("studio journal: \(error.localizedDescription)")
        }
        let recentTitles = journal
            .suffix(StudioWanderLane.Material.bulletLimit)
            .reversed()
            .map(\.work.title)

        let material = StudioWanderLane.Material(
            invitations: invited.lines,
            recentJournalTitles: Array(recentTitles),
            cares: cares.enumerated().map { offered in
                "[w\(offered.offset + 1)] \(offered.element.about) — \(offered.element.open ?? "")"
                    + (offered.element.touchedSince.map { "; " + $0 } ?? "")
            }
        )
        return (material, sourceFailures, cares.map(\.id), careGeneration)
    }

    private func studioInvitations() async -> (lines: [String], sourceFailures: [String]) {
        let store = StudioStore(dataRoot: dataRoot)
        var sourceFailures: [String] = []
        var invitations: [StudioEncounterCandidate]
        do {
            let engine = rootEngine
            invitations = try await store.namedEncounterIntake { input in
                try await engine().callReadPart(id: "studio-intake", input: input, actions: ["studio.intake.read"],
                    origin: "studio_wander:intake")
            }
        } catch {
            invitations = []
            sourceFailures.append("named encounter intake: \(error.localizedDescription)")
        }
        do {
            let journaled = try await store.journaledWorkIdentities()
            let indexer = try KnowledgeGraphIndexer(
                memorySQLitePath: dataRoot
                    .appendingPathComponent("memory/memory.sqlite")
                    .standardizedFileURL
            )
            invitations.append(contentsOf: try await indexer.unjournaledWorkCandidates(
                journaledWorks: journaled
            ))
        } catch {
            sourceFailures.append("knowledge graph work candidates: \(error.localizedDescription)")
        }
        var invitationLines: [String] = []
        do {
            let packet: [JSONValue] = invitations.map { candidate in
                .object(["source": .string(candidate.source.rawValue), "id": .string(candidate.originID),
                    "title": candidate.title.map(JSONValue.string) ?? .null,
                    "creator": candidate.creator.map(JSONValue.string) ?? .null,
                    "reference": candidate.reference.map(JSONValue.string) ?? .null])
            }
            let result = try await rootEngine().callReadPart(id: "studio-intake", input: .object([
                "operation": .string("invitations"), "candidates": .array(packet),
                "unavailable_sources": .array(sourceFailures.map(JSONValue.string))]),
                actions: ["studio.intake.read"], origin: "studio_wander:invitations")
            invitationLines = try JSONDecoder().decode([String].self, from: result.serializedData(pretty: false))
        } catch { sourceFailures.append("studio invitations: \(error.localizedDescription)") }
        return (invitationLines, sourceFailures)
    }

    public static let studioWanderSurface = "studio_wander"
}
