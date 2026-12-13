import Foundation
import PersistenceCore
import NativeAgentCore
import DeskCore
// Blueprint: | `AppToolExecutor+BatchApproval.swift` | Group eligible calls on one card |

extension AppToolExecutor {
    static let groupedApprovalReason = "_grouped_approval_reason"

    @MainActor
    func doorAsksTogether(_ entries: [JSONValue], base: [String: JSONValue], turn: Turn, execution: AppActionExecution) async throws -> JSONValue? {
        guard entries.count >= 2, base["action"] == nil,
              !PermissionLaw.personDecided(tool: "app", input: ["actions": .array(entries)], turn: turn) else { return nil }
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        if try await TrustCenter(dataRoot: root).agentOwnsLevers(turn: turn) { return nil }
        var asks: [(step: Int, words: String)] = []
        var already: [(step: Int, words: String)] = []
        var candidates: [[String: JSONValue]] = []
        for (index, entry) in entries.enumerated() {
            guard case .object(let fields) = entry, fields["cleanup"] != .bool(true) else { return nil }
            var call = base.filter { $0.key != "expected_version" && !ToolNameAliases.appDeedKeys.contains($0.key) }
            call.merge(fields.filter { !["expect", "as", "cleanup"].contains($0.key) }) { $1 }
            guard let normalized = try? Self.doorBatchCall(call) else { return nil }
            call = normalized
            if base["preview"] == .bool(true) { call["preview"] = .bool(true) }
            guard call["preview"] != .bool(true) else { return nil }
            let requested = JSONValue.trimmedScalarTextOrEmpty(call["action"])
            if requested.isEmpty {
                let read = try? await Self.doorStoreRead { [call] in
                    try Self.doorReadOnly(call, turn: turn, dataRoot: root)
                }
                guard read != nil else { return nil }
                continue
            }
            guard let action = (try? await AppActions.resolvedAction(requested, dataRoot: root, turn: turn))?.action else { return nil }
            let args = call["args"]?.objectValue ?? [:]
            if action.readOnly(args: args) { continue }
            guard !Self.doorCarriesFound(.object(args)),
                  let ask = try await doorAsk(action, args: args, root: root, turn: turn, execution: execution) else { return nil }
            candidates.append(call)
            switch ask {
            case .ask(let words): asks.append((step: index + 1, words: words))
            case .already(let words): already.append((step: index + 1, words: words))
            }
        }
        guard asks.count >= 2 else { return nil }
        let said = asks.dropLast().map { $0.words }.joined(separator: ", ") + " and " + (asks.last?.words ?? "")
        let asIs = already.isEmpty ? "" : " Already so, and left as it is: " + already.map { $0.words }.joined(separator: ", ") + "."
        let detail = "\(said.prefix(1).uppercased() + said.dropFirst()) are the user's to decide. Only their yes on one card for these "
            + "\(asks.count) changes together runs them; nothing was done.\(asIs)"
        for call in candidates {
            if let refusal = await argumentRefusal(tool: "app", input: call, turn: turn, execution: execution) {
                guard case .object(var fields) = refusal else { return refusal }
                fields[Self.groupedApprovalReason] = .string(detail)
                return .object(fields)
            }
        }
        return .object([
            "status": .string("needs_person"), "reason": .string("owners_call"), "effects": .string("none"), "execution": .string("not_run"),
            "detail": .string(detail),
            "asks": .array(asks.map { .object(["step": .int(Int64($0.step)), "words": .string($0.words)]) }),
            "already": .array(already.map { .object(["step": .int(Int64($0.step)), "words": .string($0.words)]) }),
            "steps_total": .int(Int64(entries.count)),
        ])
    }

    enum DoorAsk { case ask(String), already(String) }

    @MainActor
    private func doorAsk(_ action: AppAction, args: [String: JSONValue], root: URL, turn: Turn, execution: AppActionExecution) async throws -> DoorAsk? {
        if try await TrustCenter(dataRoot: root).agentOwnsLevers(turn: turn) { return nil }
        if action.id == "setting.set" {
            let id = JSONValue.trimmedScalarTextOrEmpty(args["setting"])
            let value = args["value"] ?? .null
            let setting = try? await SettingsActions.setting(id: id, host: quietHost())
            let label = setting?.label ?? id
            let wanted = value == .bool(true) ? "on" : value == .bool(false) ? "off" : value.scalarText ?? "that"
            if let setting, let host = quietHost(), let current = try? await setting.read(host) {
                let asked: JSONValue? = setting.kind == .boolean ? (try? SettingsActions.boolValue(value, label)).map(JSONValue.bool) : value
                if asked == current { return .already("\(label) is already \(wanted)") }
            }
            guard case .object(let refused)? = await settingRefusal(input: action.binding.arguments(args), turn: turn, execution: execution),
                  refused["status"] == .string("needs_person") else { return nil }
            return .ask("changing \(label) to \(wanted)")
        }
        guard let lever = action.lever, lever.asks, lever.holds(args),
              !PermissionLaw.personDecided(tool: "app", input: ["action": .string(action.id), "args": .object(args)], turn: turn),
              let posture = await Self.freshQuietPosture(dataRoot: root), posture.changesAllowed else { return nil }
        return .ask((lever.name.isEmpty ? action.id : lever.name.prefix(1).lowercased() + lever.name.dropFirst()) + " (" + lever.why + ")")
    }

}
