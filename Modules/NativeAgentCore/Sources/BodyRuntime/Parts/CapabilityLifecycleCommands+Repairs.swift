import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CapabilityLifecycleCommands+Repairs.swift` | One reason, independent version-bound saves, exact retained lines and outstanding calls |

extension CapabilityLifecycleCommands {
    func repair(_ input: [String: JSONValue], parts: Parts, steer: [String], turn: Turn,
                invocation: Parts.Invocation) async -> CapabilityCommandOutcome {
        guard case .array(let requests)? = input["repairs"], !requests.isEmpty,
              input.keys.allSatisfy({ $0.hasPrefix("__") || ["verb", "preview", "repairs", "why"].contains($0) }),
              let why = input["why"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !why.isEmpty, why.count <= Parts.whyLimit, let host = invocation.host else {
            return CapabilityCommandOutcome(false, "Send one why and repairs:[{id,version,edits}] through the app door.",
                ["status": .string("refused"), "effects": .string("none")])
        }
        let preview = input["preview"] == .bool(true)
        var results: [JSONValue] = []
        for request in requests {
            guard !Task.isCancelled else { break }
            let result = await repairOne(request, why: why, context: input, parts: parts, steer: steer, turn: turn,
                                         host: host, invocation: invocation)
            results.append(.object(result))
        }
        let saved = results.count { $0.objectValue?["saved"] == .bool(true) }
        let complete = results.count == requests.count && results.allSatisfy { $0.objectValue?["ok"] == .bool(true) }
        let reported = results.compactMap { $0.objectValue?["effects"]?.stringValue }
        let effects: String
        if reported.contains("unknown") { effects = "unknown" }
        else if reported.contains("partial") || !complete && reported.contains("occurred") { effects = "partial" }
        else { effects = saved > 0 ? "occurred" : "none" }
        let status = complete ? (preview ? "preview" : "ok") : saved > 0 ? "partial" : "failed"
        let detail = preview ? "Checked \(results.count) of \(requests.count) revisions." : "Saved \(saved) of \(requests.count) revisions."
        return CapabilityCommandOutcome(complete, detail, ["status": .string(status), "effects": .string(effects),
            "why": .string(why), (preview ? "would_repairs" : "repairs"): .array(results), "unrun": .int(Int64(requests.count - results.count))])
    }

    private func repairOne(_ request: JSONValue, why: String, context: [String: JSONValue], parts: Parts, steer: [String],
                           turn: Turn, host: any OwnedProgramToolHost, invocation: Parts.Invocation) async -> [String: JSONValue] {
        guard let fields = request.objectValue, fields.count == 3, let id = fields["id"]?.stringValue,
              AbilityStore.isAbilityID(id), id != Parts.turnID, let version = fields["version"]?.stringValue,
              !version.isEmpty, let edits = fields["edits"], let list = edits.arrayValue, !list.isEmpty,
              list.allSatisfy({ $0.objectValue?.count == 2 }) else {
            return ["id": request.objectValue?["id"] ?? .null, "ok": .bool(false), "status": .string("refused"), "effects": .string("none"),
                "detail": .string("Each repair takes an exact ability id, version and edits:[{old,new}].")]
        }
        var result: [String: JSONValue] = ["id": .string(id), "base": .string(version), "ok": .bool(false), "effects": .string("none")]
        do {
            guard let selected = try parts.row(id), selected["id"] == .string(id), let base = try parts.latest(selected) else {
                throw PartError.invalid("No selected JavaScript ability with this id.")
            }
            if base.digest != version {
                result["status"] = .string("stale")
                result["detail"] = .string("The selected version changed. Read it before editing.")
            } else {
                var single = context.filter { $0.key.hasPrefix("__") || $0.key == "preview" }
                single["id"] = .string(id)
                single["why"] = .string(why)
                single["edits"] = edits
                single["__repair_version"] = .string(version)
                let outcome = await runPart(verb: "save", input: single, steer: steer, turn: turn, invocation: invocation)
                result.merge(outcome.fields) { _, new in new }
                result["detail"] = .string(outcome.detail)
                result["ok"] = .bool(outcome.ok)
                if single["preview"] == .bool(true) { return result }
                if let digest = outcome.fields["candidate_digest"]?.stringValue,
                   outcome.ok || outcome.fields["effects"] == .string("occurred") {
                    result["saved"] = .bool(true)
                    result["effects"] = .string("occurred")
                    let saved = try parts.store.load(id: id, digest: digest)
                    result["read_back"] = .string(saved.digest)
                    result["lines"] = Self.changedLines(from: base.program.source, to: saved.program.source)
                    result["evidence"] = .object(["action": .string("ability.read-version"),
                        "args": .object(["id": .string(id), "version": .string(saved.digest)])])
                }
            }
            guard let live = try parts.row(id), let latest = try parts.latest(live) else {
                throw PartError.invalid("No version remains selected.")
            }
            result["selected"] = .string(latest.digest)
            let expected = result["read_back"]?.stringValue ?? version
            if latest.digest != expected {
                result["reopen"] = Parts.readCall(id)
                result["ok"] = .bool(false)
            }
            var remaining = try await parts.passages(latest, host: host, turn: turn).gone
            if let active = live["codeFingerprint"]?.stringValue, active != latest.digest {
                let current = try parts.store.load(id: id, digest: active)
                remaining += try await parts.passages(current, host: host, turn: turn).gone
            }
            result["remaining"] = .array(remaining.map(\.value))
            if !remaining.isEmpty {
                result["ok"] = .bool(false)
            }
        } catch {
            result["ok"] = .bool(false)
            result["readback_failure"] = .string(error.localizedDescription)
        }
        return result
    }

    private static func changedLines(from before: String, to after: String) -> JSONValue {
        let original = OwnedProgram.Analysis.lines(before)
        let saved = OwnedProgram.Analysis.lines(after)
        let changes: [JSONValue] = saved.difference(from: original).map { change in
            switch change {
            case .insert(let index, let text, _): .object(["line": .int(Int64(index + 1)), "text": .string(text)])
            case .remove(let index, _, _): .object(["removed": .int(Int64(index + 1))])
            }
        }
        return .array(changes)
    }
}
