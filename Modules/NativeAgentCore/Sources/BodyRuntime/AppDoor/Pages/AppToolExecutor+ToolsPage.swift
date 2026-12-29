import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
import DeskCore
// Blueprint: | `AppToolExecutor+ToolsPage.swift` | Tools list, retained ability, repairs and census of call and admission evidence |

extension AppToolExecutor {
    @concurrent static func toolsPage(_ page: QuietToolPage, item: String, offset: Int, root: URL, jobStore: AgentJobStore,
                                      surface: String, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        if item.hasPrefix("repairs:") {
            let host = AppScriptRunner.Host(call: { _, _, _ in .null }, dataRoot: root, jobStore: jobStore, execution: execution, catalogTurn: turn)
            return try await Parts(root: root).repairPage(item, host: host, turn: turn)
        }
        if item.lowercased() == "census" {
            return try await Self.doorAbilityCensus(root: root, jobStore: jobStore, surface: surface, turn: turn, execution: execution)
        }
        if !item.isEmpty {
            let read = try await Parts(root: root).read(item, offset: offset, reach: turn.reach)
            guard case .object(let fields) = read, fields["status"] == .string("ok") else { return ChatToolOutcome.refusedBeforeRunning(read) }
            return .object(["status": .string("ok"), "page": .string(page.id), "item": read])
        }
        var list = JSONValue.objectOrEmpty(try Parts(root: root).list(offset: offset, reach: turn.reach, versioned: true))
        list["page"] = .string(page.id)
        list["title"] = .string(page.title)
        if list["has_more"] == .bool(true) {
            list["next_call"] = .object(["page": .string("tools"), "args": .object(["offset": list["next_offset"] ?? .int(0)])])
        }
        return .object(list)
    }

    @concurrent private static func doorAbilityCensus(root: URL, jobStore: AgentJobStore, surface: String, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let abilities = AbilityStore(dataRoot: root)
        let programs = OwnedProgramStore(root: abilities.root)
        let senses = FileSenseRegistry(dataRoot: root)
        let files = try abilities.files()
        let host = AppScriptRunner.Host(call: { _, _, _ in .null }, dataRoot: root, jobStore: jobStore, execution: execution, catalogTurn: turn)
        let key = try ManifestSigner(dataRoot: root).existingSigningKey()
        var rows: [[String: JSONValue]] = []
        var registered: [[String: JSONValue]] = []
        var pending: [String] = []
        for identity in files {
            for slot in AbilityStore.Slot.allCases {
                guard let file = try abilities.read(id: identity.id, slot: slot) else { continue }
                let descriptor = file.metadata["candidate"]?.objectValue ?? [:]
                let record = file.record
                if file.kind == .part {
                    if slot == .current { registered.append(record) }
                    if slot == .next { pending.append(file.id) }
                }
                let native = record["language"] == .string("native")
                let guidance = file.pathExtension == "md"
                let digest = JSONValue.trimmedScalarTextOrEmpty(descriptor["program"]?.objectValue?["version"])
                let status = JSONValue.trimmedScalarTextOrEmpty(record["status"])
                var blocks: [JSONValue] = []
                var callFit: JSONValue = .null
                var validated = native || guidance, admitted = native || guidance
                if !native && !guidance && file.kind != .turn {
                    do {
                        let candidate = try programs.load(id: file.id, digest: digest)
                        var callsFit = true
                        do {
                            let parts = Parts(root: root)
                            let found = try await parts.passages(candidate, host: host, turn: turn)
                            if !found.gone.isEmpty {
                                callsFit = false
                                callFit = .object(["status": .string("stale_dependency"), "passages": .array(found.gone.map(\.value))])
                                blocks.append(callFit)
                            }
                            let door = try parts.dependencyDoor(candidate,
                                invocation: .init(host: host, execution: execution.programExecution(turn: turn, surface: surface)))
                            let unavailable = try candidate.program.dependencies.filter { try door.dependencyShape($0) == nil }
                            if callsFit {
                                callFit = .object(["status": .string(unavailable.isEmpty ? "static_calls_fit" : "contracts_unavailable"),
                                    "unavailable": .array(unavailable.map(JSONValue.string))])
                            }
                        } catch {
                            callsFit = false
                            let failure = ownedFailure(error, code: "census_evidence_unreadable", owner: file.id,
                                instruction: "Correct the named call with ability.save and keep the reviewed version.",
                                next: ["action": .string("ability.read"), "args": .object(["id": .string(file.id)])], effects: .none)
                            callFit = failure; blocks.append(failure)
                        }
                        guard !digest.isEmpty, let key else {
                            throw ToolFailureError("The exact JS version has no sealed validation proof.", effects: .none, owner: file.id,
                                nextCall: ToolFailureError.call("app", ["action": .string("ability.read"), "args": .object(["id": .string(file.id)])]),
                                code: "validation_proof_missing", instruction: "Read the exact source, then save and validate that version before conversion.",
                                    recovery: .inspect)
                        }
                        _ = try programs.proof(candidate, key: key)
                        validated = callsFit
                        if slot != .next {
                            if file.kind == .part {
                                if status == "active" {
                                    let parts = Parts(root: root)
                                    try await parts.checkAdmission(candidate)
                                    admitted = true
                                }
                            } else {
                                let sense = try FileSenseRegistry.record(candidate)
                                admitted = record["candidateDigest"] == .string(candidate.digest) && record["version"] == .int(Int64(sense.version))
                            }
                            if ["active", "on"].contains(status), !admitted {
                                blocks.append(failure("version_not_admitted", "The selected JS version is not admitted.",
                                    extra: ["remedy": .object(["kind": .string("inspect"),
                                        "instruction": .string("Read this exact version before enabling it; do not admit different code."),
                                        "next_call": .object(["tool": .string("app"), "input": .object([
                                            "action": .string(file.kind == .sense ? "sense.versions" : "ability.read"),
                                            "args": .object([file.kind == .sense ? "sense_id" : "id": .string(file.id)])])])])]))
                            }
                        }
                    } catch {
                        let failure = ownedFailure(error, code: "census_evidence_unreadable", owner: file.id,
                            instruction: "Read this ability's retained source and resolve the reported evidence failure before conversion.",
                            next: ["action": .string("ability.read"), "args": .object(["id": .string(file.id)])], effects: .none)
                        if callFit == .null { callFit = failure }
                        blocks.append(failure)
                    }
                }
                let version = record["codeFingerprint"] ?? record["candidateDigest"] ?? record["version"] ?? .null
                var row: [String: JSONValue] = ["kind": .string(file.kind.rawValue), "id": .string(file.id),
                    "name": record["name"] ?? .string(file.id),
                    "role": .string(slot == .current ? "registered" : slot == .previous ? "previous" : "proposed"),
                    "language": .string(native ? "native" : guidance ? "guidance" : record["language"] == .string("swift") ? "Swift" : "JS"), "status": .string(
                        status),
                    "source": .string(try abilities.path(id: file.id, slot: slot, pathExtension: file.pathExtension).path),
                    "source_digest": .string(file.bodyDigest), "selected_version": version,
                    "validation": .string(file.kind == .turn ? "run_by_stem"
                        : admitted && validated ? "accepted" : validated ? "validated" : "unvalidated"),
                    "counterpart": validated && !digest.isEmpty ? .object(["id": .string(file.id), "version": .string(digest),
                        "status": .string(admitted ? "accepted" : "validated")]) : .null,
                    "blocks_cutover": .array(slot == .previous ? [] : blocks)]
                if callFit != .null { row["call_fit"] = callFit }
                if slot == .next { row["pending_version"] = .string(digest) }
                if slot == .previous, !blocks.isEmpty { row["unavailable"] = .array(blocks) }
                row.merge(file.kind == .sense ? record.filter { ["reach", "mode"].contains($0.key) } : file.part) { _, value in value }
                rows.append(row)
            }
        }
        let stored = Set(files.map(\.id))
        for sense in try await senses.allChecked() where !stored.contains(sense.id) {
            let sources = sense.language == .native ? [:] : try senses.sourceFiles(sense)
            let body = sense.entry.flatMap { sources[$0] }
            rows.append(["kind": .string("sense"), "id": .string(sense.id), "name": .string(sense.corner.key),
                "role": .string("built_in"), "language": .string(sense.language == .native ? "native" : "JS"),
                "status": .string(sense.status.rawValue), "source": .string("NativeAgent.app/Contents/Resources/Senses"),
                "selected_version": .int(Int64(sense.version)), "validation": .string("bundled"),
                "source_digest": body.map { .string(SHA256Hex.of($0)) } ?? .null,
                "counterpart": .null, "blocks_cutover": .array([]),
                "reach": try .fromEncodable(sense.reach), "mode": .string(sense.mode.rawValue)])
        }
        let blocked = rows.count { !($0["blocks_cutover"]?.arrayValue ?? []).isEmpty }
        var census: [String: JSONValue] = ["status": .string("ok"), "page": .string("tools"), "item": .string("census"),
            "complete": .bool(blocked == 0), "blocked": .int(Int64(blocked)), "entries": .array(rows.map(JSONValue.object)),
            "note": .string("""
                JS needs sealed proof, current dependencies and admission. Computed arguments and unavailable contracts are checked at call time. \
                Unavailable previous versions do not block current ones.
                """)]
        census["state_totals"] = .object(Parts.stateTotals(registered, pending: pending.count).mapValues { .int(Int64($0)) })
        census["pending_ids"] = .array(pending.sorted().map(JSONValue.string))
        census["version"] = .string(try doorVersion(page: "tools", item: "census", ["content": .object(census)]))
        return .object(census)
    }
}
