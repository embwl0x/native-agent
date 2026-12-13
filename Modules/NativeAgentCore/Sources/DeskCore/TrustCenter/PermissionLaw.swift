import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PermissionLaw.swift` | `PermissionLaw`: posture, class, reach, and Pause and unattended admission by kind of work |

public enum PermissionPosture: Sendable {
    case fullMac
    case work
    case readOnly
}

public enum PermissionLaw {
    public enum Verdict: String, Codable, Sendable, Equatable {
        case auto
        case confirm
        case blocked
    }

    package struct BoundPersonCall: TurnPart, Sendable {
        package static let unset: Self? = nil
        package let act: PersonAct
        package let submitted: [String: JSONValue]
        package let bound: [String: JSONValue]
        package init(act: PersonAct, submitted: [String: JSONValue], bound: [String: JSONValue]) {
            self.act = act
            self.submitted = submitted
            self.bound = bound
        }
    }

    public static func requestFileAccessRefusal(tool: String, input: [String: JSONValue], turn: Turn?) throws -> ToolFailureError? {
        guard let turn else { return nil }
        let ceiling = turn.fileAccessCeiling
        let control = "the originating request's fileAccess setting (phone: Chat > File access)"
        if let invalid = ceiling.invalidMode {
            return ToolFailureError("request.fileAccess=\(invalid) is unrecognized; no file access was inferred.",
                argumentPath: "request.fileAccess", accepted: ICloudChatFileAccessPolicy.acceptedIDs.sorted().joined(separator: ", "), effects: .none,
                instruction: "Correct \(control) to a recognized mode, then submit a new request. Accepted modes: "
                    + ICloudChatFileAccessPolicy.acceptedIDs.sorted().joined(separator: ", ") + ".")
        }
        if ceiling.noPathfulReads, ToolNameAliases.canonical(tool) == "read",
           case .string(let path)? = input["path"], !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ToolFailureError("request.fileAccess=none blocks read with an explicit path. The request issuer must resubmit with file access.",
                effects: .none, owner: "request.fileAccess", tap: control, personDecides: true,
                code: "request_file_access_none", status: .refused,
                instruction: "Ask the request issuer to grant Read only (fileAccess=read_only) or the intended broader access at \(control), "
                    + "then submit a new request. Every originating ceiling carried by the request must permit explicit-path reads.")
        }
        if ceiling.readOnly, try toolClass(tool, input: input, turn: turn) != .read, !voice(tool: tool, input: input, turn: turn) {
            return ToolFailureError("request.fileAccess=read_only blocks \(tool); nothing ran. The request issuer must resubmit with write access.",
                effects: .none, owner: "request.fileAccess", tap: control, personDecides: true,
                code: "request_read_only", status: .refused,
                instruction: "Ask the request issuer to grant changes at \(control): Auto (fileAccess=auto), Workspace (workspace) or Full Mac (full), "
                    + "as intended, then submit a new request. Every originating ceiling carried by the request must permit changes; "
                    + "an approval cannot widen read_only.")
        }
        return nil
    }

    public static let fullMacSteeredTurn = """
        A turn an agent you have not trusted steers is held to Work mode: its effect card quotes its ask. Just this runs one call; the next \
        protected call asks again. For this task elevates the card's peers until the run ends. Approve alone means Just this.
        """

    public static func posture(_ policy: [String: JSONValue]) -> PermissionPosture {
        posture(permissionLevel: policy["permissionLevel"]?.scalarText ?? "",
                outsideWorkspaceDefault: (
                    JSONValue.objectOrEmpty(policy["filePolicy"])["outsideWorkspaceDefault"])?.scalarText ?? "")
    }

    public static func posture(permissionLevel: String, outsideWorkspaceDefault: String) -> PermissionPosture {
        if outsideWorkspaceDefault == "allow" || permissionLevel == "full_mac_os" { return .fullMac }
        return permissionLevel == "strict" ? .readOnly : .work
    }

    package enum Work {
        case toolCall(tool: String, input: [String: JSONValue], turn: Turn?)
        case effectAuthority
        case unattended(userAuthorizedRecovery: Bool)
    }

    package static let unattendedAutonomyOff = "autonomy_off"

    static func pauseEnabled(policy: [String: JSONValue]) -> Bool {
        SecurityCenter.bool(JSONValue.objectOrEmpty(policy["securityPolicy"])["killSwitchEnabled"], default: false)
    }

    package static func workRefusal(policy: [String: JSONValue], for work: Work)
        -> (reason: String, detail: String, remedy: JSONValue, keepCausalOffer: Bool)? {
        let paused = pauseEnabled(policy: policy)
        let detail: String
        let keepCausalOffer: Bool
        switch work {
        case .toolCall(let tool, let input, let turn) where paused && personDecided(tool: tool, input: input, turn: turn):
            return nil
        case .toolCall, .effectAuthority:
            guard paused else { return nil }
            detail = "trust/policy.json securityPolicy.killSwitchEnabled=true stops this action."
            keepCausalOffer = false
        case .unattended(let userAuthorizedRecovery):
            let autonomy = policy["enableAutonomy"] == .bool(true)
            if !paused {
                guard !autonomy, posture(policy) != .fullMac else { return nil }
                return (unattendedAutonomyOff, "Trust Center autonomy is disabled",
                    Repair.why(owner: "Autonomy", tap: "Trust > Autonomy", instruction: "Only the user can turn Autonomy on."), false)
            }
            keepCausalOffer = autonomy || posture(
                permissionLevel: policy["permissionLevel"]?.stringValue ?? "", outsideWorkspaceDefault: "deny") == .fullMac
            if userAuthorizedRecovery && keepCausalOffer { return nil }
            detail = "Pause everything is on"
        }
        return ("pause_everything", detail,
            Repair.why(owner: "trust/policy.json securityPolicy.killSwitchEnabled", tap: "Trust > Access > Security Center > Pause everything"),
            keepCausalOffer)
    }

    public static func agentOwnsLevers(posture: PermissionPosture, turn: Turn?) -> Bool {
        posture == .fullMac && CapabilityLifecycle.turnWriteCheck(turn)() == nil
    }

    public static func answer(tool: String, input: [String: JSONValue]?, policy: [String: JSONValue],
                              dataRoot: URL, turn: Turn?) throws -> (toolClass: ToolClass, level: Verdict, reason: String, remedy: JSONValue?) {
        let roots = SecurityCenter.trustedWorkspaceRoots(
            filePolicy: JSONValue.objectOrEmpty(policy["filePolicy"]), dataRoot: dataRoot)
        let capabilities = try input.map { try SecurityCenter.profile(tool: SecurityCenter.policyToolName(tool),
                                                                         input: $0, dataRoot: dataRoot, turn: turn, trustedWorkspaceRoots: roots).capabilities }
        return try answer(tool: tool, input: input, policy: policy, capabilities: capabilities, turn: turn)
    }

    static func answer(tool: String, input: [String: JSONValue]?, policy: [String: JSONValue],
                       capabilities: CapabilitySet?, turn: Turn?) throws -> (toolClass: ToolClass, level: Verdict, reason: String, remedy: JSONValue?) {
        let peer = CapabilityLifecycle.turnWriteCheck(turn)()
        let capped = peer != nil && posture(policy) == .fullMac
        let posture = capped ? .work : posture(policy)
        let (toolClass, level) = try judge(tool: tool, input: input, posture: posture, capabilities: capabilities, turn: turn)
        let mode = posture == .fullMac ? "Full Mac" : posture == .readOnly ? "Safe" : "Work mode"
        let named = try AppActionBinding.answeredVerb(tool: tool, input: input ?? [:], turn: turn)
            ?? (tool == "app" ? input?["action"]?.stringValue : nil) ?? tool
        if let refusal = try requestFileAccessRefusal(tool: tool, input: input ?? [:], turn: turn) {
            return (toolClass, .blocked, refusal.localizedDescription, refusal.remedy())
        }
        if let input, personDecided(tool: tool, input: input, turn: turn) {
            return (toolClass, level, "The user decided \(named) themself; it runs as theirs.", nil)
        }
        if let input, let lever = try lever(tool: tool, input: input, turn: turn),
           !(lever.asks && agentOwnsLevers(posture: posture, turn: turn)) {
            let why = "\(named)" + (lever.name.isEmpty ? "" : " (\(lever.name))") + " is the user's lever: \(lever.why)."
            let reason = level == .confirm ? "\(lever.name.isEmpty ? named : lever.name) is the user's to decide: \(lever.why). It runs only if they approve."
                : lever.asks ? why + " Safe allows no ask for it; nothing ran."
                : why + " It needs the user themself, so the agent's call is refused; nothing ran."
            return (toolClass, level, reason, Repair.why(owner: "the user's lever \(named)",
                tap: level == .confirm ? "the card it raised (Approve or Decline)" : "its own row, on the user's Mac or phone"))
        }
        var reason = "trust/policy.json: \(mode) judges \(named) as \(toolClass), autonomy=\(level.rawValue)."
        if capped, let peer {
            let who = peer.message.components(separatedBy: ", so ").first.map { $0.replacingOccurrences(of: "This turn was steered by ", with: "") }
                ?? "another agent"
            reason += " Full Mac is capped to Work mode while \(who) steers this turn; your answer to its card lifts it."
        }
        let remedy: JSONValue?
        if level == .auto {
            remedy = nil
        } else if capped, toolClass != .destructive, let peer, let tap = peer.tap {
            remedy = Repair.why(owner: peer.owner ?? "trust/policy.json", tap: tap)
        } else {
            remedy = Repair.why(owner: "Trust posture: \(mode)", tap: toolClass == .destructive
                ? "Today > approval card > Approve or Decline" : capped ? "Trust > Connected agents" : "Trust > What I may do > Standing")
        }
        return (toolClass, level, reason, remedy)
    }

    static func judge(tool: String, input: [String: JSONValue]?, posture: PermissionPosture,
                      capabilities: CapabilitySet?, turn: Turn?) throws -> (toolClass: ToolClass, level: Verdict) {
        let toolClass = try toolClass(tool, input: input ?? [:], turn: turn)
        if let input, personDecided(tool: tool, input: input, turn: turn) { return (toolClass, .auto) }
        if let input, let lever = try lever(tool: tool, input: input, turn: turn),
           !(lever.asks && agentOwnsLevers(posture: posture, turn: turn)) {
            return (toolClass, leverVerdict(asks: lever.asks, posture: posture))
        }
        let users = try toolClass >= .send || reachesUser(tool, input: input, capabilities: capabilities ?? [], turn: turn)
        return (toolClass, verdict(toolClass, reachesPerson: users, posture: posture))
    }

    static func verdict(_ toolClass: ToolClass, reachesPerson: Bool, posture: PermissionPosture) -> Verdict {
        switch (toolClass, posture) {
        case (.read, _): .auto
        case _ where !reachesPerson: .auto
        case (_, .readOnly): .blocked
        case (.destructive, _): .confirm
        case (_, .fullMac): .auto
        case (_, .work): .confirm
        }
    }

    static func leverVerdict(asks: Bool, posture: PermissionPosture) -> Verdict {
        guard asks, posture != .readOnly else { return .blocked }
        return posture == .fullMac ? .auto : .confirm
    }

    public enum Act: String, CaseIterable, Sendable {
        case change
        case send
        case delete
        case lever
        case own
        case read
    }

    public static func verdict(_ act: Act, posture: PermissionPosture) -> Verdict {
        switch act {
        case .change: verdict(.write, reachesPerson: true, posture: posture)
        case .send: verdict(.send, reachesPerson: true, posture: posture)
        case .delete: verdict(.destructive, reachesPerson: true, posture: posture)
        case .lever: leverVerdict(asks: true, posture: posture)
        case .own: verdict(.write, reachesPerson: false, posture: posture)
        case .read: verdict(.read, reachesPerson: false, posture: posture)
        }
    }

    public static func toolClass(_ tool: String, input: [String: JSONValue], turn: Turn?, parts: AppActionBinding.PartLookup? = nil) throws -> ToolClass {
        let name = ToolNameAliases.canonical(tool)
        if AuthoredToolEffects.shellIrreversible(name, input: input) { return .destructive }
        if AuthoredToolEffects.shellReadOnly(name, input: input) { return .read }
        if name == "app" {
            let named = if case .string(let text)? = input["action"] {
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } else { false }
            guard named, input["preview"] != .bool(true) else { return .read }
            guard let action = try AppActionBinding.action(input: input, turn: turn, parts: parts) else { return .write }
            return declaredRead(action) || action.folded ? .read : action.toolClass
        }
        if AuthoredToolEffects.isPrimitiveEffect(name) {
            return effectClass(AuthoredToolEffects.primitiveEffect(name, arguments: .object(input)).capabilities)
        }
        let action = try AppActionBinding.action(tool: name, input: input, turn: turn, parts: parts)
            ?? AppActionBinding.binding(ToolNameAliases.authoredAction(name), turn: turn, parts: parts)
        if let action, declaredRead(action) { return .read }
        let native = AppActionBinding.declaredClass(name)
        let declared = native ?? action?.toolClass ?? .write
        return native == .send && input["dry_run"] == .bool(true) ? .write : declared
    }

    private static func declaredRead(_ action: AppActionBinding) -> Bool {
        action.read && action.mayRead
    }

    public static func personDecided(tool: String, input: [String: JSONValue], turn: Turn?) -> Bool {
        personForm(tool: tool, input: input, turn: turn) != nil
    }

    public static func admitting(tool: String, input: [String: JSONValue], turn: Turn) -> Turn {
        guard let act = turn.personAct else { return turn }
        guard let form = personForm(tool: tool, input: input, turn: turn), act.spend(form) else { return turn.with(\.personAct, nil) }
        return turn
    }

    private static func personForm(tool: String, input: [String: JSONValue], turn: Turn?) -> PersonAct.Form? {
        guard let act = turn?.personAct else { return nil }
        let input = if tool == "app", let binding = turn?[BoundPersonCall.self], binding.act === act,
                       PersonAct.sameAppCall(binding.bound, input) { binding.submitted } else { input }
        if act.covers(tool: tool, input: input) { return .call }
        if act.input["actions"] != nil, ToolNameAliases.canonical(tool) == "app" {
            let calls = decidedCalls(act)
            let places = calls.indices.filter { PersonAct.sameAppCall(calls[$0], input) }
            if let step = places.first(where: { !act.isSpent(.step($0)) }) ?? places.first { return .step(step) }
        }
        guard act.tool == "app", case .string(let action)? = act.input["action"],
              let binding = AppActionBinding.declaredBinding(action), binding.folded else { return nil }
        let ran = ToolNameAliases.ranCall("app", input: act.input)
        guard ran.tool == ToolNameAliases.canonical(tool), ran.input.allSatisfy({ input[$0.key] == $0.value }),
              input.filter({ !$0.key.hasPrefix("__") }).allSatisfy({ ran.input[$0.key] != nil || binding.fixedInput[$0.key] == $0.value })
        else { return nil }
        return .folded
    }

    public static func decidedCalls(_ act: PersonAct) -> [[String: JSONValue]] {
        guard act.tool == "app" else { return [] }
        guard case .array(let entries)? = act.input["actions"] else { return [act.input] }
        return entries.map { entry in
            ToolNameAliases.normalizedBatchStep((entry.objectValue ?? [:]).filter { !ToolNameAliases.appStepKeys.contains($0.key) })
        }
    }

    public static func personDecided(setting id: String, value: JSONValue, turn: Turn?) -> Bool {
        guard let act = turn?.personAct else { return false }
        let wanted = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return decidedCalls(act).contains { call in
            let args = call["args"]?.objectValue ?? [:]
            return call["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "setting.set"
                && args["setting"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
                && args["value"] == value
        }
    }

    public static func voice(tool: String, input: [String: JSONValue], turn: Turn?) -> Bool {
        (try? AppActionBinding.action(tool: tool, input: input, turn: turn))?.voice == true
    }

    public static func lever(tool: String, input: [String: JSONValue], turn: Turn?) throws -> AppActionBinding.Lever? {
        guard !(tool == "app" && input["preview"] == .bool(true)) else { return nil }
        return try AppActionBinding.action(tool: tool, input: input, turn: turn)?.lever
    }

    public static func doorClass(action: String, args: [String: JSONValue], turn: Turn?, parts: AppActionBinding.PartLookup? = nil) throws -> ToolClass? {
        let call: [String: JSONValue] = ["action": .string(action), "args": .object(args)]
        guard try AppActionBinding.action(input: call, turn: turn, parts: parts) != nil else { return nil }
        let ran = ToolNameAliases.ranCall("app", input: call)
        return try toolClass(ran.tool, input: ran.input, turn: turn, parts: parts)
    }

    static func reachesUser(_ tool: String, input: [String: JSONValue]?, capabilities: CapabilitySet, turn: Turn?) throws -> Bool {
        let name = ToolNameAliases.canonical(tool)
        if input != nil, !capabilities.isDisjoint(with: .userReaching) { return true }
        if name == "app" { return false }
        if let schema = AppActionBinding.declaredSchema(name) { return schema.reach == .person }
        return try AppActionBinding.binding(ToolNameAliases.authoredAction(name), turn: turn)?.reach != .agent
    }

    public static func humanDecides(action: String, payload: JSONValue, turn: Turn?, parts: AppActionBinding.PartLookup? = nil) throws -> Bool {
        guard case .object(let payload) = payload else { return false }
        var input: [String: JSONValue] = [:]
        if case .object(let fields)? = payload["input"] { input = fields }
        return try toolClass(action, input: input, turn: turn, parts: parts) == .destructive
    }

    public static func reach(ofPermissions permissions: [String]) -> ToolReach {
        permissions.contains { PartReachGrant($0)?.agentOwned != true } ? .person : .agent
    }

    public static func permissionClass(_ permission: String) -> ToolClass {
        switch PartReachGrant(permission) {
        case .flag(.appDataRead)?, .appRead?: return .read
        default: break
        }
        guard AuthoredToolEffects.isPrimitiveEffect(permission) else { return .write }
        return effectClass(AuthoredToolEffects.primitiveEffect(permission, arguments: nil).capabilities)
    }

    static func effectClass(_ capabilities: CapabilitySet) -> ToolClass {
        if !capabilities.isDisjoint(with: .destructiveClass) { return .destructive }
        if capabilities.contains(.externalSend) { return .send }
        return capabilities.contains(.safeRead) ? .read : .write
    }
}
