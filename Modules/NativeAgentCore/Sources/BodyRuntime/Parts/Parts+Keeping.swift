import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import CryptoKit
import NativeAgentShared
// Blueprint: | `Parts+Keeping.swift` | The one admission that makes a version the working one, rehearsing its examples first; switching off and dropping, whose repairs are closed before they are said to be; owner-off authority |

extension Parts {
    func mutate(_ id: String, ownerAuthorized: Bool = false, enabling: Bool = false, turn: Turn?,
                _ change: ([String: JSONValue]?) throws -> [String: JSONValue]) throws {
        try AbilityStore.withLock {
            var rows = try self.storedRows()
            let index = rows.firstIndex { $0["id"] == .string(id) }
            let row = try change(index.map { rows[$0] })
            if let index { rows[index] = row } else { rows.append(row) }
            try abilities.saveRegistry(.array(rows.map(JSONValue.object)), kind: .part, ownerAuthorized: ownerAuthorized, enabling: enabling, turn: turn)
        }
    }

    public static func keepRefusal(origin: JSONValue?, name: String, fullMac: Bool) -> String? {
        let fields = fields(origin ?? .null)
        switch originKind(origin) {
        case "peer"?: return """
            \(name) came from untrusted agents \(JSONValue.stringArray(fields["peers"]).joined(separator: ", ")), so keeping it is the user's card for this exact \
            version
            """
        case nil: return "\(name) has no attested origin, so keeping it is the user's"
        default: break
        }
        return fullMac ? nil : "Below Full Mac, keeping an ability is the owner's"
    }

    @discardableResult
    func admit(id: String, digest: String, by: String, ownerAuthorized: Bool = false, invocation: Invocation,
        opening: () -> Void = {}) async throws -> JSONValue? {
        let candidate = try store.load(id: id, digest: digest)
        try await checkDependencies(candidate, invocation: invocation)
        let signer = ManifestSigner(dataRoot: root)
        let key = try await signer.loadOrCreateSigningKey()
        if try await followsShipped(candidate, invocation: invocation) { try store.follow(candidate, key: key, turn: invocation.execution.turn) }
        else if OwnedProgramStore.awaitsRehearsal(candidate, proof: try store.existingProof(candidate, key: key)) {
            let engine = NativeAgentEngine.forRoot(root)
            do {
                _ = try await rehearse(candidate, capture: false, input: nil, faceSampleInput: nil,
                    facePages: [engine.pages, engine.phoneMemoryPages], invocation: invocation)
            } catch let failure as SenseFailure where ["validation_failed", "fixture_mismatch", "bad_input", "bad_face"].contains(failure.code) {
                try Task.checkCancellation()
                throw PartError.examplesFailed(failure.message)
            }
        } else { try store.kept(candidate, key: key, turn: invocation.execution.turn) }
        opening()
        let proof = try store.proof(candidate, key: key)
        let admission = try await signer.sign(["id": .string(id), "candidate": .string(digest), "proof": proof, "by": .string(by)])
        let path = try abilities.path(id: id).path, stamp = Self.now()
        try await store.keep(candidate, key: key, ownerAuthorized: ownerAuthorized, turn: invocation.execution.turn) { value in
            guard case .array(var rows) = value, let index = rows.firstIndex(where: { Self.fields($0)["id"] == .string(id) }),
                  case .object(var row) = rows[index],
                  row["candidateDigest"] == .string(digest) || row["candidateDigest"] == nil && row["codeFingerprint"] == .string(digest) else {
                throw PartError.invalid("\(id)'s waiting version is no longer \(digest.prefix(12)); read it and keep the one it shows.")
            }
            var declared = Self.fields(candidate.manifest).filter { $0.value != .null }
            declared["id"] = .string(candidate.id)
            let origin = self.merged([declared["origin"]] + Self.recorded(row))
            row.removeValue(forKey: "params")
            row.removeValue(forKey: "why")
            row.merge(declared) { $1 }
            row["origin"] = origin; row["language"] = .string("javascript"); row["inputSchema"] = candidate.program.schema
            row["actions"] = .array(candidate.program.dependencies.map(JSONValue.string))
            if row["status"] == .string("disabled") { row["enabledAt"] = .string(stamp) }
            row["status"] = .string("active"); row["codeFingerprint"] = .string(digest); row["activePath"] = .string(path)
            row["admission"] = .object(admission)
            for key in ["disabledBy", "disabledReason", "phase"] { row.removeValue(forKey: key) }
            row["promotedAt"] = .string(stamp); row["updatedAt"] = .string(stamp)
            rows[index] = .object(row); value = .array(rows)
        }
        return try? abilities.changeTrial(id: id, .reconcile(by: by == "user" ? "person" : "agent"), turn: invocation.execution.turn)
    }

    private enum KeepPlan {
        case stopped(Outcome)
        case guidance(String, String, [String: JSONValue])
        case code(String, String, String, OwnedProgramStore.Candidate, String, [String: JSONValue])

        func preview(ownerAuthorized: Bool) -> Outcome {
            switch self {
            case .stopped(let outcome):
                return (outcome.ok, outcome.text, outcome.fields.merging(["effects": .string("none")]) { $1 })
            case .guidance(_, let name, let fields):
                return (true, "Would turn \(name) back on.", fields.merging(["would_status": .string("active")]) { $1 })
            case .code(_, let name, _, _, let proof, let fields):
                return (true, "Would keep \(name) and turn it on" + proof,
                        fields.merging(["would_status": .string("active"), "would_admit": .string(ownerAuthorized ? "owners" : "hers")]) { $1 })
            }
        }
    }

    private func prepareKeep(_ named: String, row: [String: JSONValue]?, version: String?, fullMac: Bool, ownerAuthorized: Bool,
        turn: Turn?) throws -> KeepPlan {
        guard let row, let id = Self.string(row, "id") else { return .stopped(try unknown(named)) }
        let name = Self.string(row, "name") ?? id, status = Self.string(row, "status") ?? ""
        var fields: [String: JSONValue] = ["id": .string(id), "name": .string(name), "state_before": .string(status)]
        guard let digest = Self.string(row, "candidateDigest") ?? Self.string(row, "codeFingerprint") else {
            guard version == nil, status == "disabled", try abilities.read(id: id)?.pathExtension == "md" else {
                let failure = Self.revisionInspection("no_ability_code", "\(id) has no code to keep. Save JavaScript defining run(input) with ability.save.",
                    id: id)
                return .stopped((false, failure.message, fields.merging(["reason": .string(failure.code), "effects": .string("none"), "remedy": failure
                    .remedy ?? .null]) { $1 }))
            }
            if !ownerAuthorized, let why = CapabilityLifecycle.requiresOwnerToEnable(row) ? "The user switched \(name) off, so turning it back on is theirs"
                : Self.keepRefusal(origin: self.merged([row["origin"]]), name: name, fullMac: fullMac) {
                return .stopped((false, why + ". Nothing changed.", fields.merging(["reason": .string("owners_call")]) { $1 }))
            }
            return .guidance(id, name, fields)
        }
        if version != digest {
            return .stopped((false, "version must be the version ability.read shows for \(name): its waiting one, or its current one when none waits. Nothing changed.",
                    fields.merging(["reason": .string("bad_input"), "next_call": .object(["action": .string("ability.read"),
                        "args": .object(["id": .string(id)])])]) { $1 }))
        }
        if status == "active", row["candidateDigest"] == nil {
            return .stopped((true, "\(name) is already on.", fields.merging(["changed": .bool(false)]) { $1 }))
        }
        let ownersOff = !ownerAuthorized && CapabilityLifecycle.requiresOwnerToEnable(row)
        do { _ = try CapabilityLifecycle.preservingOwnerOff(row, before: row, ownerAuthorized: ownerAuthorized || ownersOff, enabling: true, preview: true,
            turn: turn) }
        catch let error as ToolFailureError {
            return .stopped((false, error.localizedDescription, fields.merging(["reason": .string("owners_call"), "remedy": error.remedy()]) { $1 }))
        }
        let candidate = try store.load(id: id, digest: digest)
        for verb in Hand.entries(in: Self.fields(candidate.manifest)["answers"]) {
            guard let first = try Hand.at(verb, root: root), first.id != id else { continue }
            return .stopped((false, first.taken + " Nothing changed.", fields.merging(["reason": .string("hand_taken"),
                "next_call": .object(["action": .string("ability.read"), "args": .object(["id": .string(first.id)])])]) { $1 }))
        }
        let key: SymmetricKey?
        do { key = try ManifestSigner(dataRoot: root).existingSigningKey() }
        catch { throw ManifestSigningError.keyUnavailable(error.localizedDescription) }
        let proof = try store.existingProof(candidate, key: key)
        let proved = proof != nil
        let origin = self.merged([Self.fields(candidate.manifest)["origin"]] + Self.recorded(row))
        fields["candidate_digest"] = .string(digest)
        if !ownerAuthorized, let why = ownersOff ? "The user switched \(name) off, so turning it back on is theirs"
            : Self.keepRefusal(origin: origin, name: name, fullMac: fullMac) {
            guard proved else {
                return .stopped((false, "Rehearse \(name)'s waiting version with ability.validate before it goes to the user. Nothing changed.",
                        fields.merging(["next_call": .object(["action": .string("ability.validate"), "args": .object(["id": .string(id)])])]) { $1 }))
            }
            return .stopped((false, why + ": they read it and keep it. Nothing changed.",
                    fields.merging(["needs_owner": .bool(true), "reason": .string("owners_call"),
                                    "review": .object(["version": .string(digest), "code": .string(candidate.program.source),
                                        "manifest": candidate.manifest, "fixtures": candidate.fixtures,
                                        "dependencyShapes": candidate.dependencyShapes, "prior": candidate.prior]),
                                    "would_status": .string("active"), "would_admit": .string("owners_card")]) { $1 }))
        }
        guard proved || !ownerAuthorized else {
            return .stopped((false, "Rehearse \(name)'s waiting version before keeping it.", fields))
        }
        return .code(id, name, digest, candidate, OwnedProgramStore.awaitsRehearsal(candidate, proof: proof) ? " once its examples hold in rehearsal."
            : proved ? "." : ", sealed as kept: its first real run is its proof.", fields)
    }

    public func keepEligibility(_ record: ToolRecord, fullMac: Bool, ownerAuthorized: Bool, turn: Turn?) -> Outcome {
        do { return try AbilityStore.withLock {
            try prepareKeep(record.id, row: row(record.id), version: record.reviewedKeepDigest,
                            fullMac: fullMac, ownerAuthorized: ownerAuthorized, turn: turn).preview(ownerAuthorized: ownerAuthorized)
        } }
        catch {
            var fields = Self.fields(ToolHost.failure(error, effects: "none", execution: "not_run"))
            let detail = "Keeping \(record.id) could not be assessed: \(error.localizedDescription)"
            fields["detail"] = .string(detail)
            if fields["reason"] == .string("world_error") {
                fields["reason"] = .string("keep_eligibility_unavailable"); fields["failure_code"] = fields["reason"]
            }
            if fields["remedy"] == nil || fields["remedy"] == .null {
                fields["remedy"] = Repair.reconcile(instruction: "Read this ability and resolve the reported cause before assessing whether to keep it.",
                    nextCall: Self.readCall(record.id))
            }
            return (false, detail, fields)
        }
    }

    public func enable(_ named: String, version: String?, fullMac: Bool,
                       ownerAuthorized: Bool, preview: Bool = false, invocation: Invocation) async -> Outcome {
        var attempted = false
        do {
            let plan = try AbilityStore.withLock {
                let plan = try prepareKeep(named, row: try row(named), version: version, fullMac: fullMac, ownerAuthorized: ownerAuthorized, turn: invocation
                    .execution.turn)
                if !preview, case .guidance(let id, let name, _) = plan {
                    attempted = true
                    try mutate(id, ownerAuthorized: ownerAuthorized, enabling: true, turn: invocation.execution.turn) { current in
                        guard var row = current, row["status"] == .string("disabled") else { throw PartError.invalid(
                            "\(name) changed meanwhile; read it again.") }
                        row["status"] = .string("active"); row["enabledAt"] = .string(Self.now()); row["updatedAt"] = row["enabledAt"]
                        for key in ["disabledBy", "disabledReason"] { row.removeValue(forKey: key) }
                        return row
                    }
                }
                return plan
            }
            if preview { return plan.preview(ownerAuthorized: ownerAuthorized) }
            switch plan {
            case .stopped(let outcome):
                return (outcome.ok, outcome.text, outcome.fields.merging(["effects": .string("none")]) { $1 })
            case .guidance(_, let name, let fields):
                return (true, "\(name) is on: it is guidance, read with ability.read.", fields)
            case .code(let id, let name, let digest, let candidate, _, let fields):
                let declared = JSONValue.stringArray(candidate.manifest.objectValue?["wake"])
                _ = try Self.checkedWakes(declared)
                let signals = ownerAuthorized ? [] : declared
                let (outcome, watches): (Outcome, Result<[JSONValue], SenseFailure>) = try await PartWakeCoordinator.withFileWatches(
                    signals, dataRoot: root, declaration: .part(id), isDeclared: { $0.ok }) {
                    attempted = true
                    try await admit(id: id, digest: digest, by: ownerAuthorized ? "user" : "agent",
                        ownerAuthorized: ownerAuthorized, invocation: invocation)
                    guard try self.row(id)?["status"] == .string("active") else {
                        return (false, "Keeping \(name) could not be confirmed after reading it again.", fields.merging([
                            "reason": .string("keep_unconfirmed"), "effects": .string("unknown"),
                            "remedy": Repair.reconcile(instruction: "Read the selected status and version before another change.",
                                nextCall: Self.readCall(id))]) { $1 })
                    }
                    guard candidate.program.entry.callable else {
                        return (true, "\(name) is on. It is a page, drawn by face(input), never called; it defines no run(input).", fields)
                    }
                    let part = Self.fields(candidate.manifest)
                    var on = fields
                    on["run"] = Self.verb(id, part).map(JSONValue.string)
                    on["next_call"] = Self.firstCall(id, part)
                    return (true, "\(name) is on: \(Self.runWords(id, part)).", on)
                }
                var kept = outcome.fields
                kept["detail"] = .string(outcome.text)
                if outcome.ok { kept = await Self.scheduleReceipt(id, declared, in: kept, dataRoot: root) }
                let receipt = PartWakeCoordinator.fileWatchReceipt(watches, in: kept)
                let detail = receipt["detail"]?.stringValue ?? outcome.text
                if case .failure = watches { return (false, detail, receipt) }
                return (outcome.ok, detail, receipt)
            }
        } catch PartError.examplesFailed(let difference) {
            return (false, "\(named) was not turned on because its examples did not hold: \(difference) What was on stays as it was. Mend it with "
                + "ability.save edits, or send corrected fixtures if the example is what is wrong.",
                ["reason": .string("examples_failed"), "effects": .string("none"), "execution": .string("rehearsed"),
                 "next_call": .object(["action": .string("ability.read"), "args": .object(["id": .string(named)])])])
        } catch { return Self.mutationFailure(error, named: named, operation: "enable", attempted: attempted) }
    }

    public func disable(_ named: String, reason: String?, steer: [String] = [], fullMac: Bool, ownerAuthorized: Bool, turn: Turn?) async -> Outcome {
        var attempted = false
        do {
            guard let row = try row(named), let id = Self.string(row, "id") else { return try unknown(named) }
            let name = Self.string(row, "name") ?? id
            let fields: [String: JSONValue] = ["id": .string(id), "name": .string(name), "state_before": row["status"] ?? .null]
            if let refusal = Self.overrideRefusal(row, name: name, fullMac: fullMac, ownerAuthorized: ownerAuthorized) {
                return (false, refusal, fields.merging(["effects": .string("none")]) { $1 })
            }
            let untrusted = steer.filter { !CapabilityLifecycle.ownerTrusts(root, $0) }
            let by = ownerAuthorized ? "owner" : untrusted.isEmpty ? "hers" : "peer"
            guard row["status"] != .string("disabled") || by == "owner" && row["disabledBy"] != .string("owner") else {
                return (true, "\(name) is already off.", fields.merging(["changed": .bool(false)]) { $1 })
            }
            attempted = true
            try mutate(id, ownerAuthorized: ownerAuthorized, turn: turn) { current in
                guard var row = current else { throw PartError.notFound(named) }
                row["status"] = .string("disabled"); row.removeValue(forKey: "phase")
                let who = by == "owner" ? "the user" : untrusted.isEmpty ? "the agent" : untrusted.joined(separator: ", ")
                row["disabledBy"] = .string(by)
                row["disabledReason"] = .string("Switched off by \(who)" + (reason.map { ": " + $0 } ?? "."))
                row["updatedAt"] = .string(Self.now())
                return row
            }
            return (true, by == "owner" ? "\(name) is off; the user turns it back on." : "\(name) is off; ability.enable turns it back on.",
                    fields.merging(["disabled_by": .string(by)]) { $1 })
        } catch { return Self.mutationFailure(error, named: named, operation: "disable", attempted: attempted) }
    }

    public func drop(_ named: String, pending: Bool, fullMac: Bool, ownerAuthorized: Bool, preview: Bool, turn: Turn?) async -> Outcome {
        var attempted = false
        do {
            guard let row = try row(named), let id = Self.string(row, "id") else {
                return try unknown(named)
            }
            let name = Self.string(row, "name") ?? id
            let fields: [String: JSONValue] = ["id": .string(id), "name": .string(name)]
            if pending {
                guard try abilities.read(id: id, slot: .next) != nil else {
                    return (false, "\(name) has no waiting version; nothing changed.", fields.merging([
                        "reason": .string("no_waiting_version"), "effects": .string("none"),
                        "remedy": Repair.terminal(instruction: "There is no draft to discard; no further drop call is needed.")]) { $1 })
                }
                if preview { return (true, "Would discard \(name)'s waiting version.", fields) }
                attempted = true
                try AbilityStore.withLock {
                    if try abilities.read(id: id) == nil { try abilities.remove(id: id, turn: turn) } else { try abilities.remove(id: id, slot: .next,
                        turn: turn) }
                }
                _ = try? abilities.changeTrial(id: id, .reconcile(by: ownerAuthorized ? "person" : "agent"), turn: turn)
                return (true, "\(name)'s waiting version was discarded.", fields)
            }
            if let refusal = Self.overrideRefusal(row, name: name, fullMac: fullMac, ownerAuthorized: ownerAuthorized) { return (false, refusal, fields) }
            let versions = try AbilityStore.Slot.allCases.filter { try abilities.read(id: id, slot: $0) != nil }.map { slot in
                switch slot {
                case .current: "its current version"
                case .previous: "its earlier version"
                case .next: "its waiting draft"
                }
            }
            let goes = (versions + ["its notebook", "its run and trial record"]).joined(separator: ", ")
            let shipped = try AbilityStore.seedURL(id) != nil
            let returns = !shipped ? "" : " The app ships \(name), so its own version comes back at the next launch; "
                + "ability.disable {id:\"\(id)\"} is what keeps it off."
            attempted = !preview
            try abilities.remove(id: id, ownerAuthorized: ownerAuthorized, preview: preview, turn: turn)
            if preview { return (true, "Would delete \(name) permanently: \(goes)." + returns, fields) }
            return (true, "Dropped \(name) permanently: \(goes)." + returns, fields)
        } catch { return Self.mutationFailure(error, named: named, operation: "drop", attempted: attempted) }
    }

    static func mutationFailure(_ error: Error, named: String, operation: String, attempted: Bool) -> Outcome {
        let cause = ToolHost.failure(error, effects: attempted ? "unknown" : "none", execution: attempted ? "attempted" : "not_run")
        var fields = Self.fields(cause)
        let detail = "ability.\(operation) for \(named) did not complete: \(error.localizedDescription)"
        fields["detail"] = .string(detail)
        fields["effects"] = .string(attempted ? "unknown" : "none")
        if fields["reason"] == .string("world_error") {
            fields["reason"] = .string("ability_\(operation)_failed"); fields["failure_code"] = fields["reason"]
        }
        if attempted {
            fields["result"] = cause
            fields["remedy"] = Repair.reconcile(instruction: """
                A write was attempted; its final state is unconfirmed. Read \(named)'s status and retained versions before another change, then address \
                the reported cause.
                """, nextCall: readCall(named))
        } else if fields["remedy"] == nil || fields["remedy"] == .null {
            fields["remedy"] = Repair.reconcile(
                instruction: "No mutation was attempted. Read this ability and address the reported cause before changing it.", nextCall: readCall(named))
        }
        return (false, detail, fields)
    }

    static func overrideRefusal(_ row: [String: JSONValue], name: String, fullMac: Bool, ownerAuthorized: Bool) -> String? {
        guard row["overrides"] == .string("built_in"), !fullMac, !ownerAuthorized else { return nil }
        return "\(name) is your version of a built-in skill, so switching it off, dropping it or changing its version is the user's. Ask them."
    }
}
