import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+Staging.swift` | Stage a saved version, keep it once admitted or leave it a draft with what its examples missed, open or set aside its trial |

extension Parts {
    func stageSaveCandidate(_ candidate: OwnedProgramStore.Candidate, id: String, name: String, manifest: [String: JSONValue],
        actions: [String], calls: OwnedProgram.Calls, opening: (kept: String, why: String)?,
        keptSelf: (kept: OwnedProgramStore.Candidate, why: String?)?, keepNow: Bool, fullMac: Bool,
        invocation: Invocation, timing: SaveTiming) async throws -> [String: JSONValue] {
        var timing = timing
        let stamp = Self.now()
        enum Staging { case none, attempted, committed }
        var staged = Staging.none
        timing.validateMS = timing.milliseconds(since: timing.started)
        do {
            try mutate(id, turn: invocation.execution.turn) { current in
                guard OwnedProgramStore.selection(current.map(JSONValue.object)) == candidate.prior else {
                    throw PartError.invalid("\(id) changed while it was being saved; save against its current version.")
                }
                try store.stage(candidate, turn: invocation.execution.turn, writing: { staged = .attempted })
                staged = .committed
                var row = current ?? manifest.merging(["status": .string("draft"), "createdAt": .string(stamp)]) { $1 }
                row["updatedAt"] = .string(stamp)
                row["candidateDigest"] = .string(candidate.digest); row["candidatePrior"] = candidate.prior
                row["candidateValidation"] = .string("invalid")
                row["proposalPath"] = .string(try abilities.path(id: id, slot: .next).path)
                row = try CapabilityLifecycle.preservingOwnerOff(row, before: current, turn: invocation.execution.turn)
                row["candidateSelection"] = OwnedProgramStore.selection(.object(row))
                return row
            }
            var receipt: [String: JSONValue] = ["status": .string("saved"), "id": .string(id), "name": .string(name),
                "candidate_digest": .string(candidate.digest), "actions": .array(actions.map(JSONValue.string))]
            if !calls.warnings.isEmpty { receipt["warnings"] = .array(calls.warnings.map(JSONValue.string)) }
            let change = opening.map { AbilityStore.TrialChange.open(version: candidate.digest, kept: $0.kept, why: $0.why) }
                ?? keptSelf.map { AbilityStore.TrialChange.settingAside(version: candidate.digest, why: $0.why) } ?? .reconcile(by: "agent")
            func openTrial() {
                do {
                    if let trial = try abilities.changeTrial(id: id, change, turn: invocation.execution.turn) { receipt["trial"] = trial }
                    else if opening != nil || keptSelf != nil {
                        receipt["accounting_error"] = .string("\(id)'s trial changed meanwhile, so this version was saved without a trial change.")
                    }
                } catch { receipt["accounting_error"] = .string(error.localizedDescription) }
            }
            let person = invocation.execution.turn?.personAct != nil
            if keepNow {
                let wasOff = try keptSelf != nil && row(id)?["status"] == .string("disabled")
                let proving = ContinuousClock.now
                do {
                    if let closed = try await admit(id: id, digest: candidate.digest, by: person ? "user" : "agent", ownerAuthorized: person,
                        invocation: invocation, opening: {
                            timing.proofMS = timing.milliseconds(since: proving)
                            openTrial()
                        }) {
                        receipt["trial"] = closed
                    }
                } catch PartError.examplesFailed(let difference) {
                    timing.proofMS = timing.milliseconds(since: proving)
                    if opening == nil { openTrial() } else { _ = try? abilities.changeTrial(id: id, .reconcile(by: "agent"), turn: invocation.execution.turn) }
                    let status = try row(id)?["status"] ?? .null
                    receipt["ability_status"] = status
                    receipt["rehearsal"] = .object(["status": .string("failed"), "difference": .string(difference)])
                    receipt["next_call"] = .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])
                    let stays = status == .string("active") ? " The version that works stays on." : ""
                    let again = opening == nil ? "" : " No trial opened, so send trial and why again."
                    receipt["detail"] = .string("""
                        \(name) waits as a draft because its examples did not hold: \(difference)\(stays) Mend it with ability.save edits, or send \
                        corrected fixtures if the example is what is wrong.\(again)
                        """)
                    return timing.timed(receipt)
                }
                receipt["status"] = .string("kept"); receipt["ability_status"] = .string("active")
                if wasOff {
                    let off = await disable(id, reason: "It was off before its trial was set aside.", fullMac: fullMac, ownerAuthorized: person,
                                      turn: invocation.execution.turn)
                    guard off.0 else { throw PartError.saveRefusal("\(name)'s trial was set aside, but it could not be left off as it was: \(off.1)") }
                    receipt["ability_status"] = .string("disabled")
                    receipt["next_call"] = .object(["action": .string("ability.enable"), "args": .object([
                        "id": .string(id), "version": .string(candidate.digest)])])
                    receipt["detail"] = .string("\(name) is kept and still off, as it was before its trial was set aside.")
                    return timing.timed(receipt)
                }
                if candidate.program.entry.callable {
                    receipt["next_call"] = Self.firstCall(id, manifest)
                    let proof = candidate.fixtures.arrayValue?.isEmpty == false ? "its examples held" : "its first real run is its proof"
                    let open = receipt["next_call"]?.objectValue?["args"]?.objectValue?.isEmpty == false
                        ? " Replace each null in next_call.args with the required input." : ""
                    receipt["detail"] = .string("\(name) is kept and on: \(Self.runWords(id, manifest)); \(proof).\(open)")
                } else {
                    receipt["next_call"] = .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])
                    receipt["detail"] = .string("\(name) is kept and on. It is a page, drawn by face(input), never called; it defines no run(input).")
                }
                return timing.timed(receipt)
            }
            openTrial()
            receipt["ability_status"] = try row(id)?["status"] ?? .null
            receipt["next_call"] = .object(["action": .string("ability.validate"), "args": .object(["id": .string(id)])])
            receipt["detail"] = .string("\(name) is saved as a draft. ability.validate rehearses it; ability.enable keeps it "
                + (fullMac ? "(yours when it is your own work)." : "(below Full Mac, the user's card)."))
            return timing.timed(receipt)
        } catch {
            switch staged {
            case .none: throw error
            case .attempted, .committed:
                throw PartError.stagedButFailed(digest: candidate.digest, committed: staged == .committed, why: error.localizedDescription)
            }
        }
    }

    func setAside(_ id: String, accounting: [String: JSONValue], why: String?, steer: [String], fullMac: Bool, origin given: JSONValue?,
        invocation: Invocation) async throws -> [String: JSONValue] {
        guard let open = accounting["trial"] else { throw PartError.saveRefusal("\(id) has no open trial to set aside. To stop it running: ability.disable {id:\"\(id)\"}.") }
        guard case .object(let trial) = open, let version = Self.string(trial, "version"), let keptKey = Self.string(trial, "kept") else {
            throw PartError.saveRefusal("\(id)'s open trial is unreadable in \(AbilityStore.runsPath); repair that record before setting it aside.")
        }
        let selected = try abilities.read(id: id).flatMap(abilities.identity)
        guard selected == version else {
            guard let selected, try abilities.read(id: id, slot: .next).flatMap(abilities.identity) == version else {
                throw PartError.saveRefusal("\(id)'s trial of \(version.prefix(12)) was superseded: the current version is neither it nor its waiting draft.")
            }
            let turn = invocation.execution.turn
            try abilities.changeTrial(id: id, .settingAside(version: selected, why: why), turn: turn)
            try abilities.remove(id: id, slot: .next, turn: turn)
            let closed = try abilities.changeTrial(id: id, .reconcile(by: turn?.personAct == nil ? "agent" : "person"), turn: turn)
            return ["status": .string("ok"), "id": .string(id), "effects": .string("occurred"), "version": .string(selected), "trial": closed ?? .null,
                    "ability_status": try row(id)?["status"] ?? .null,
                    "detail": .string("\(id)'s trial version was a waiting draft, never kept: it is discarded, and the kept version is current as it was.")]
        }
        guard let keptFile = try abilities.read(id: id, slot: .previous), abilities.versionKey(keptFile) == keptKey,
              let keptDigest = abilities.identity(keptFile) else {
            throw PartError.saveRefusal("The kept version \(keptKey) is no longer \(id)'s retained previous version, so it cannot be saved forward.")
        }
        let kept = try store.load(id: id, digest: keptDigest)
        var receipt = try await save(["id": .string(id)], steer: steer, fullMac: fullMac, origin: given, invocation: invocation,
            keptSelf: (kept, why))
        receipt["detail"] = .string("The earlier version \(keptKey) was saved forward as a new version. " + (Self.string(receipt, "detail") ?? ""))
        return receipt
    }

    func declaredActions(_ manifest: [String: JSONValue], program: OwnedProgram?) async throws -> [String] {
        let earlier = JSONValue.stringArray(manifest["declaredActions"] ?? manifest["actions"])
        guard manifest["declaredActions"] == nil, let program else { return earlier }
        let calls = try await OwnedProgramRunner(dataRoot: root).analyze(program).calls
        let derived = Set(AbilityStore.reachActions(try Self.declaredStrings(Self.fields(manifest["reach"] ?? .null)["capabilities"],
            name: "reach.capabilities")) + calls.literal.filter { $0.inferred && !$0.primitive }.map(\.id))
        return earlier.filter { !derived.contains($0) }
    }
}
