import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Faults+Core.swift` | What Doctor's checks, the background loops, the runs of this build macOS ended, turns cut short and the agent's own abilities, watches and senses say is wrong with them now |

extension Faults {
    static func doctor(_ root: URL) async -> [Fault] {
        let loop = DoctorLoopRecovery.checkPrefix, manager = BackgroundLoopLifetimes.shared
        var rows = await NativeAgentEngine.forRoot(root).doctor.report?.checks ?? []
        if await manager.isRunning() {
            rows.removeAll { $0.id.hasPrefix(loop) || $0.id == DoctorLoopHealth.doctorCheckID }
            let reading = await DoctorLoopRecovery.measure(manager: manager, dataRoot: root)
            rows += (reading.details.isEmpty ? [reading.aggregate] : reading.details)
                .map { $0.settled(liveAvailable: $0.repair_available == true, coreAvailable: false) }
        }
        return rows.compactMap { row in
            guard row.ask == nil, row.id != AbilityFilesCheck.checkID, let remedy = row.remedy else { return nil }
            return Fault(id: "doctor.check:" + row.id, title: row.title, words: NativeAppSecretRedactor.redactText(row.detail), since: nil,
                         remedy: remedy, page: "page:diagnostics/" + row.id)
        }
    }

    static func endings(_ root: URL) throws -> [Fault] {
        let running = NativeAgentBuildIdentity.current.version
        let reports = try AppLife.recent(root, count: 50).compactMap { life -> SystemReport? in
            guard life.build == running, case .report(let report) = life.end else { return nil }
            return report
        }
        return Dictionary(grouping: reports, by: \.words).compactMap { words, same in
            same.first.map { newest in
                Fault(id: "app.ended:" + newest.file.lastPathComponent, title: "I was cut off",
                    words: "This build of me " + words + (same.count > 1 ? ", \(same.count) times." : "."), since: newest.at,
                    remedy: Repair.remedy(owner: newest.file.path, nextCall: nil,
                        tap: "Tell NativeAgent's maintainer; the report macOS wrote is at \(newest.file.path)."), page: "page:diagnostics")
            }
        }
    }

    static func cutOffTurns(_ root: URL) async throws -> [Fault] {
        try unfinished(root).compactMap { kept -> Fault? in
            let (session, turn) = kept
            let words: String, since: Date?, steeredBy: [String]?
            do {
                guard let checkpoint = try TurnCheckpoint.read(dataRoot: root, sessionId: session, turnId: turn),
                      checkpoint.acceptedAt < AbandonedTurnReconciler.processEpoch else { return nil }
                words = checkpoint.deliveryPending ? "Its answer is saved, and the place it was asked from has not taken it."
                    : "It was cut short, and what it kept has not been finished."
                (since, steeredBy) = (checkpoint.updatedAt, checkpoint.peerSources)
            } catch { (words, since, steeredBy) = ("What it kept could not be read: " + error.localizedDescription, nil, nil) }
            return Fault(id: "turn.checkpoint:" + turn, title: "A turn that was cut short", words: words, since: since,
                remedy: Repair.remedy(owner: AbandonedTurnReconciler.owner(sessionId: session, turnId: turn),
                    nextCall: Repair.call(AbandonedTurnReconciler.repairCall(sessionId: session, turnId: turn)), tap: nil),
                page: "chat:" + session, steeredBy: steeredBy)
        }
    }

    static func unfinished(_ root: URL) throws -> [(session: String, turn: String)] {
        let running = Set(ChatCancelFlag.inFlightTurns(dataRoot: root).map(\.turnId))
        let found = try TurnCheckpoint.unfinished(dataRoot: root)
        if let error = found.unread.values.first { throw error }
        return found.turns.filter { !running.contains($0.turnId) }.map { (session: $0.sessionId, turn: $0.turnId) }
    }

    static func abilities(_ root: URL) async throws -> [Fault] {
        let store = AbilityStore(dataRoot: root), inventory = try store.inventory()
        var faults = AbilityFilesCheck.seedFailures(root).map { failure in
            Fault(id: "ability.seed:" + (failure.components(separatedBy: ": ").first ?? failure), title: "An ability the app ships was not installed", words: failure, since: nil,
                  remedy: Repair.remedy(owner: "NativeAgent code: bundled abilities", nextCall: nil,
                      tap: "Tell NativeAgent's maintainer: \(failure)"), page: "page:diagnostics")
        }
        faults += inventory.damaged.map { damage in
            Fault(id: "ability.file:" + damage.id + ":" + damage.slot.rawValue, title: damage.id, words: damage.failure.localizedDescription, since: nil,
                  remedy: damage.failure.remedy(), page: "page:capabilities", ability: damage.id)
        }
        let states = try store.states(), wakes = await CapabilitiesFace.Wakes.read(root)
        for (file, slot) in inventory.files where slot == .current && file.record["status"] != .string("disabled") {
            let page = "page:tools/" + file.id
            for watch in wakes.unheld[file.id] ?? [] {
                faults.append(Fault(id: "ability.wake:" + file.id + ":" + watch.signal, title: file.id, words: watch.words, since: watch.since,
                    remedy: repair(file, store: store, instruction: "Correct what wakes it, or make the watched place readable."),
                    page: page, ability: file.id))
            }
            guard let failed = AbilityStore.failedRun(states[file.id]?.objectValue ?? [:],
                version: .string(store.identity(file) ?? file.bodyDigest)) else { continue }
            let kind = failed.remedy.objectValue?["kind"]?.stringValue
            guard !["person_decides", "correct_arguments", "inspect"].contains(kind ?? "") else { continue }
            faults.append(Fault(id: "ability.run:" + file.id, title: file.id, words: failed.words, since: failed.since,
                remedy: kind == "repair" ? failed.remedy : repair(file, store: store, instruction: """
                    Revise its code, keep this version and settle what its last run already did. Do only what remains; never repeat an effect to \
                    prove the repair.
                    """), page: page, ability: file.id, steeredBy: failed.steeredBy))
        }
        faults += ToolPrimitiveBroker.stillRunning().map { program in
            Fault(id: "ability.program:" + String(program.pid), title: program.part,
                words: "A program it started will not end (process group \(program.pid)): " + program.words, since: program.since,
                remedy: Repair.remedy(owner: "Process group \(program.pid)", nextCall: nil,
                    tap: "End process \(program.pid) in Activity Monitor, or restart NativeAgent."), page: "page:tools/" + program.part)
        }
        if let failure = SensesHub.shared.installationFailure {
            faults.append(Fault(id: "senses.installation", title: "Senses", words: "Senses did not register: " + failure.words, since: failure.since,
                remedy: Repair.remedy(owner: "Senses installation", nextCall: nil, tap: "Restart NativeAgent.",
                    instruction: "Ask the user to restart NativeAgent; if it fails again, report the named cause to its maintainer."), page: "page:diagnostics"))
        }
        if let unread = wakes.unread {
            faults.append(Fault(id: "ability.wakes", title: "What wakes the abilities", words: "It could not be read: " + unread, since: nil,
                remedy: Repair.remedy(owner: "Ability wakes", nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("tools")])]),
                    tap: nil), page: "page:tools"))
        }
        return faults
    }

    private static func repair(_ file: AbilityStore.File, store: AbilityStore, instruction: String) -> JSONValue {
        let source = store.root.appendingPathComponent(file.id + "." + file.pathExtension).path
        return Repair.remedy(owner: source + " > " + (store.identity(file) ?? file.bodyDigest),
            nextCall: .object(["tool": .string("app"), "input": .object(["action": .string(file.kind == .sense ? "sense.versions" : "ability.read"),
                "args": .object([file.kind == .sense ? "sense_id" : "id": .string(file.id)])])]),
            tap: file.kind == .turn ? "Tell NativeAgent's maintainer that its turn part failed; every version of it is kept at \(source)." : nil,
            instruction: instruction)
    }
}
