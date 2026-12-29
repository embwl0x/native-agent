import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `Parts+TurnProgram.swift` | The agent's own turn program, revised by ability.save under trial and the save law, the version it replaces kept as turn.prev.js |

extension Parts {
    public static let turnID = "turn"

    func saveTurn(_ input: [String: JSONValue], steer: [String], fullMac: Bool, invocation: Invocation,
        timing: inout SaveTiming) async throws -> [String: JSONValue] {
        let applies: Set<String> = ["id", "code", "edits", "description", "verb", "preview", "why", "trial", "set_aside", "measure"]
        if let other = input.keys.sorted().first(where: { !$0.hasPrefix("__") && !applies.contains($0) }) {
            throw PartError.saveRefusal("\(other) does not apply to your turn program; revise it with code or edits and why, or set its trial aside.")
        }
        let measure = input["measure"]?.stringValue
        if input["measure"] != nil, measure?.isEmpty != false { throw PartError.saveRefusal("measure needs a notebook key.") }
        let settingAside = input["set_aside"] == .bool(true)
        if let trial = input["trial"] {
            guard trial == .bool(true) else { throw PartError.saveRefusal("Every revision of your turn program is a trial; send trial: true or leave it out.") }
            guard !settingAside else { throw PartError.saveRefusal("Send trial or set_aside, not both.") }
        }
        if settingAside, let extra = input.keys.sorted().first(where: { !$0.hasPrefix("__") && !["verb", "preview", "id", "set_aside", "why"].contains($0) }) {
            throw PartError.saveRefusal("set_aside puts back the kept version; send only id and why, not \(extra).")
        }
        var given: String?
        if input["why"] != nil {
            let text = (Self.string(input, "why") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw PartError.saveRefusal("why is nonempty text after trimming.") }
            guard text.count <= Self.whyLimit else { throw PartError.saveRefusal("why is at most \(Self.whyLimit) characters after trimming; this one has \(text.count).") }
            given = text
        }
        let turn = invocation.execution.turn
        let asks = turn?.personAct == nil ? Self.keepRefusal(origin: self.origin(steeredBy: steer), name: "Your turn program", fullMac: fullMac)
            : nil
        func ask(_ what: String) -> [String: JSONValue] {
            ["status": .string("needs_person"), "id": .string(Self.turnID), "effects": .string("none"),
             "detail": .string("\(asks ?? ""): \(what) waits for the user's card, and their Approve runs this same call as theirs.")]
        }
        if settingAside {
            if asks != nil { return ask("setting your own turn program aside") }
            return try await setTurnTrialAside(why: given, turn: turn, timing: &timing)
        }
        guard let current = try abilities.read(id: Self.turnID, slot: .current), current.kind == .turn else {
            throw PartError.saveRefusal("Your turn program is not installed yet; the next turn installs the seed.")
        }
        let source: String
        switch (Self.string(input, "code"), input["edits"]) {
        case (let code?, nil): source = code
        case (nil, let edits?):
            do { source = try AbilityStore.edited(current.body, edits) } catch {
                throw PartError.saveRefusal(error.localizedDescription + " The edits apply to your current turn program, which ability.read {id:\"turn\"} shows.")
            }
        case (nil, nil): throw PartError.saveRefusal("Send code or edits.")
        default: throw PartError.saveRefusal("Send code or edits, not both.")
        }
        let validationStarted = ContinuousClock.now
        _ = try await OwnedProgramRunner(dataRoot: root).analyze(source)
        let written = try await turnText(source, beside: current, over: TurnWeigh.seed(), key: ManifestSigner(dataRoot: root).checkedSigningKey())
        let revised = written.file
        timing.validateMS = timing.milliseconds(since: validationStarted)
        guard revised.body != current.body else {
            return ["status": .string("ok"), "id": .string(Self.turnID), "effects": .string("none"),
                    "detail": .string("Your turn program already reads this way.")]
        }
        guard let why = given else {
            throw PartError.saveRefusal("Every revision of your turn program is a trial: send why — what it changes and the surprise it answers, in a sentence.")
        }
        if asks != nil { return ask("this revision of your turn program, on trial with your why,") }
        let changed = try await changedFunctions(from: current.body, to: revised.body)
        _ = try AbilityStore.encode(revised)
        var receipt: [String: JSONValue] = [
            "status": .string("kept"), "id": .string(Self.turnID), "name": .string("turn program"), "ability_status": .string("active"),
            "effects": .string("occurred"), "version": .string(revised.bodyDigest),
            "weighs": written.analysis.presence("weigh"), "yours": .array(written.yours.map(JSONValue.string)),
            "detail": .string("""
                Your turn program is revised and on from your next turn, on trial: the night judges it per turn against the kept version in \
                turn.prev.js; ability.save {id:\"turn\", set_aside:true, why} saves that version forward. A step that throws swaps back to it and \
                sets the trial aside; a weigh that fails leaves what it weighs waiting and tells you. What is yours stays as you wrote it \
                through the app's updates.
                """)]
        try AbilityStore.withLock {
            guard try abilities.read(id: Self.turnID, slot: .current) == current else {
                throw PartError.saveRefusal("Your turn program changed while this revision was prepared; read it and revise that selection.")
            }
            if measure != nil { _ = try AttentionNotebook.read(dataRoot: root) }
            var kept = abilities.versionKey(current)
            var keptTurns: JSONValue?
            let retained = try abilities.read(id: Self.turnID, slot: .previous)
            if let open = try abilities.states()[Self.turnID]?.objectValue?["trial"]?.objectValue,
               open["version"]?.stringValue == current.bodyDigest, let keptKey = open["kept"]?.stringValue,
               let retained, retained.kind == .turn, abilities.versionKey(retained) == keptKey {
                kept = keptKey
                keptTurns = open["kept_turns"]
                receipt["previous"] = .string(retained.bodyDigest)
            }
            var attempted = false, previousWritten = false
            do {
                if receipt["previous"] == nil {
                    try abilities.write(current, slot: .previous, turn: turn, writing: { attempted = true })
                    previousWritten = true
                    receipt["previous"] = .string(current.bodyDigest)
                }
                try abilities.write(revised, turn: turn, writing: { attempted = true })
            } catch {
                guard attempted else { throw error }
                throw ToolFailureError("Turn-program publication did not complete. "
                    + (previousWritten ? "turn.prev.js was written; " : "A slot write was attempted; ")
                    + "inspect both retained slots before another save. \(error.localizedDescription)",
                    effects: previousWritten ? .partial : .unknown, owner: "abilities/turn.js and turn.prev.js",
                    nextCall: ToolFailureError.call("app", ["action": .string("ability.read"), "args": .object(["id": .string(Self.turnID)])]),
                    code: "turn_publication_incomplete", instruction: "Read both retained versions and reconcile this publication before revising again.",
                    recovery: .reconcile)
            }
            do {
                if let closed = try abilities.changeTrial(id: Self.turnID, .reconcile(by: "agent"), turn: turn), closed.objectValue?["verdict"] != nil {
                    receipt["superseded"] = closed
                }
                let opening = AbilityStore.TrialChange.open(version: revised.bodyDigest, kept: kept, why: why, keptTurns: keptTurns,
                    measure: measure, functions: changed)
                if let trial = try abilities.changeTrial(id: Self.turnID, opening, turn: turn) { receipt["trial"] = trial }
                else { receipt["accounting_error"] = .string("Your turn program's trial changed meanwhile, so this version was saved without a trial.") }
            } catch { receipt["accounting_error"] = .string(error.localizedDescription) }
        }
        return await reliveTurn(revised, changed: changed, receipt: receipt, turn: turn)
    }

    private func setTurnTrialAside(why: String?, turn: Turn?, timing: inout SaveTiming) async throws -> [String: JSONValue] {
        let previous = try abilities.read(id: Self.turnID, slot: .previous)
        let analysis: OwnedProgram.Analysis?
        if let previous {
            let validationStarted = ContinuousClock.now
            analysis = try await OwnedProgramRunner(dataRoot: root).analyze(previous.body)
            timing.validateMS = timing.milliseconds(since: validationStarted)
        } else { analysis = nil }
        let (saved, forward, before) = try AbilityStore.withLock {
            guard let open = try abilities.states()[Self.turnID]?.objectValue?["trial"] else {
                throw PartError.saveRefusal("""
                    Your turn program has no open trial to set aside. To drop something of yours, save code without it; code "" leaves the app's \
                    turn alone.
                    """)
            }
            guard case .object(let trial) = open, let version = Self.string(trial, "version"), let keptKey = Self.string(trial, "kept") else {
                throw PartError.saveRefusal("Your turn program's open trial is unreadable in \(AbilityStore.runsPath); repair that record before setting it aside.")
            }
            guard let current = try abilities.read(id: Self.turnID, slot: .current), current.kind == .turn else {
                throw PartError.saveRefusal("Your turn program is not installed yet; the next turn installs the seed.")
            }
            guard current.bodyDigest == version else {
                throw PartError.saveRefusal("Your turn program's trial of \(version.prefix(12)) was superseded: the current version is not it.")
            }
            guard let kept = try abilities.read(id: Self.turnID, slot: .previous), kept.kind == .turn,
                  let analysis, kept.bodyDigest == previous?.bodyDigest, abilities.versionKey(kept) == keptKey else {
                throw PartError.saveRefusal("The kept version \(keptKey) is no longer turn.prev.js, so it cannot be saved forward.")
            }
            var forward = kept
            if !AbilityStore.isSeed(kept) {
                forward = current
                forward.body = kept.body
                forward.metadata["record"] = .object(current.record)
                try store.sealTurn(&forward, analysis: analysis, key: ManifestSigner(dataRoot: root).checkedSigningKey())
            }
            var attempted = false
            do { try abilities.write(forward, turn: turn, writing: { attempted = true }) }
            catch {
                guard attempted else { throw error }
                throw ToolFailureError("Setting the turn trial aside did not complete; the current slot may have changed. \(error.localizedDescription)",
                    effects: .unknown, owner: "abilities/turn.js",
                    nextCall: ToolFailureError.call("app", ["action": .string("ability.read"), "args": .object(["id": .string(Self.turnID)])]),
                    code: "turn_publication_incomplete", instruction: "Read the retained turn versions before another save.", recovery: .reconcile)
            }
            var receipt: [String: JSONValue] = [
                "status": .string("kept"), "id": .string(Self.turnID), "name": .string("turn program"), "ability_status": .string("active"),
                "effects": .string("occurred"), "version": .string(forward.bodyDigest), "previous": .string(kept.bodyDigest),
                "set_aside": .string(current.bodyDigest), "weighs": analysis.presence("weigh"),
                "detail": .string("""
                    Your turn program's trial is set aside: the kept version \(keptKey) is saved forward and on from your next turn, and stays in \
                    turn.prev.js; the version set aside is not kept.
                    """)]
            do {
                try abilities.changeTrial(id: Self.turnID, .settingAside(version: kept.bodyDigest, why: why), turn: turn)
                let by = turn?.personAct == nil ? "agent" : "person"
                if let closed = try abilities.changeTrial(id: Self.turnID, .reconcile(by: by), turn: turn),
                   closed.objectValue?["verdict"] == .string("set_aside") {
                    receipt["trial"] = closed
                } else {
                    receipt["accounting_error"] = .string("Your turn program's trial changed meanwhile, so it was not closed as set aside.")
                }
            } catch { receipt["accounting_error"] = .string(error.localizedDescription) }
            return (receipt, forward, current)
        }
        guard let changed = try? await changedFunctions(from: before.body, to: forward.body) else { return saved }
        return await reliveTurn(forward, changed: changed, receipt: saved, turn: turn)
    }

    func turnReading(source: String, step: Int?) async throws -> [String: JSONValue] {
        var reading: [String: JSONValue] = [
            "revise": .string("""
                My functions below the line survive updates and replace the app's names. Call app_<name> for the original. \
                ability.read {id:"turn",function,body?} shows own and shipped separately. ability.save {id:"turn",edits:[{old,new}],why,measure?} \
                starts a trial next turn. measure tracks one notebook key. Read the changed function for its history. code replaces all my \
                additions, "" clears them. set_aside:true with id saves turn.prev.js forward. Below Full Mac the user approves.
                """),
        ]
        do {
            let runner = OwnedProgramRunner(dataRoot: root)
            let analysis = try await runner.analyze(source)
            let own = OwnTurn.split(source).own ?? ""
            reading["yours"] = .array(own.isEmpty ? [] : try await runner.analyze(own).statements.flatMap(\.names).map(JSONValue.string))
            reading["weighs"] = analysis.presence("weigh")
            if let step { reading["step"] = Self.step(source, step, steps: analysis.steps) }
        } catch {
            try Task.checkCancellation()
            reading["analysis_error"] = .string(error.localizedDescription)
        }
        return reading
    }
}
