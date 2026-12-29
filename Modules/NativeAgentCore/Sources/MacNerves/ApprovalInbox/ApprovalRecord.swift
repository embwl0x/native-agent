import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `ApprovalRecord.swift` | Checked approval record and its stored fields, matter and receipt projections |

public struct ApprovalRecord: Sendable, Equatable, Identifiable {
    public enum State: String, Equatable, Sendable {
        case pending
        case resolved

        public var isTerminal: Bool {
            switch self {
            case .pending: false
            case .resolved: true
            }
        }
    }

    public var id: String
    private var recordedTitle: String
    public var title: String {
        get {
            if action == "rem.proposal" { return Self.lessonTitle }
            guard let fields = payload.objectValue, fields["kind"] == .string("chat_tool_approval"),
                  let tool = fields["toolName"]?.stringValue else {
                return recordedTitle.components(separatedBy: Self.askerSeparator).last ?? recordedTitle
            }
            return (peerAsker.map { $0 + Self.askerSeparator } ?? "") + ApprovalWords.act(tool: tool, input: fields["input"], names: fields["names"]?.objectValue ?? [:])
        }
        set { recordedTitle = newValue }
    }
    private var peerAsker: String? {
        guard PeerTurnEffectPolicy.isPeerBridge(surface: payload.objectValue?["surface"]?.stringValue ?? "") else { return nil }
        return recordedTitle.components(separatedBy: Self.askerSeparator).dropLast().last
    }
    var asker: String { peerAsker ?? "the agent" }
    public static let askerSeparator = " asked: "
    public static let lessonTitle = "A lesson I want to keep"
    public var call: (act: String, says: String)? {
        guard let fields = payload.objectValue, fields["kind"] == .string("chat_tool_approval"),
              let tool = fields["toolName"]?.stringValue else { return nil }
        return ApprovalWords.call(tool: tool, input: fields["input"], names: fields["names"]?.objectValue ?? [:])
    }
    public var action: String
    public var risk: String
    public var reason: String
    public let state: State
    public var status: String { state.rawValue }
    public var payload: JSONValue
    private var recordedPayloadPreview: String
    public var payloadPreview: String {
        get {
            if let call { return call.says }
            guard action == "rem.proposal" else { return recordedPayloadPreview }
            let replacement: REMReplacement?
            if case .object(let fields) = payload,
               case .object(let proposal)? = fields["proposal"],
               case .object(let replaced)? = proposal["replaced"],
               case .string(let source)? = replaced["source"],
               case .string(let text)? = replaced["text"] {
                replacement = REMReplacement(source: source, text: text)
            } else { replacement = nil }
            guard let description = REMReplacement.describe(replacement) else { return recordedPayloadPreview }
            return recordedPayloadPreview.hasSuffix(description)
                ? recordedPayloadPreview : recordedPayloadPreview + "\n\n" + description
        }
        set { recordedPayloadPreview = newValue }
    }
    public var createdAt: String
    public var lastRequestedAt: String?

    public func shownDigest() throws -> String {
        var bound = payload.objectValue ?? [:]
        bound["waitingHeards"] = nil
        return try JSONValue.object(["id": .string(id), "action": .string(action), "title": .string(title), "reason": .string(reason),
            "says": .string(payloadPreview), "payload": .object(bound), "cause": cause.map(JSONValue.string) ?? .null]).serializedSHA256()
    }

    func shownRequest() throws -> ShownRequest { ShownRequest(id: id, digest: try shownDigest()) }

    public static func asked(_ payload: JSONValue) -> JSONValue {
        guard case .object(var fields) = payload else { return payload }
        for oneAsking in ["waitingHeards", "hostCallID"] { fields[oneAsking] = nil }
        if case .object(var origin)? = fields["origin"] {
            for oneAsking in ["answerExperienceID", "correlationId", "workIdentity", "senderSigned"] { origin[oneAsking] = nil }
            fields["origin"] = .object(origin.filter { $0.value != .null })
        }
        if case .object(var peer)? = fields["peer"] {
            for oneAsking in ["grants", "covers"] { peer[oneAsking] = nil }
            fields["peer"] = .object(peer)
        }
        return .object(fields)
    }

    public var readableAsk: String {
        let reason = self.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reason.isEmpty { return reason }
        guard ApprovalInbox.ownerReviewActions.contains(action) else { return "" }
        return payloadPreview.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public var resolvedAt: String?
    public let approvalDecision: ApprovalDecision?
    public var decision: String? { approvalDecision?.rawValue }
    public var scope: String? = nil
    public var decidedBy: String?
    public var resolutionProvenance: ApprovalResolutionProvenance?
    public var remoteResolvable: Bool
    public var localOnly: Bool
    public var executedAction: JSONValue?
    private var executionDetail: String?
    public var cause: String? = nil
    public var replacedBy: String? = nil
    public var detail: String? {
        get {
            if executedAction == nil, let startedWords { return startedWords }
            return executedAction == nil ? executionDetail : decisionWords
        }
        set { executionDetail = newValue }
    }

    package var unfinished: String? { state.isTerminal && executedAction == nil && runningSince == nil ? executionDetail : nil }

    private var startedAt: String? {
        runningSince.map { NativeTimestampFormat.parseISO8601($0)?.formatted(date: .omitted, time: .shortened) ?? $0 }
    }

    private var startedWords: String? { startedAt.map { "It started at \($0). No result is recorded yet." } }

    package var underway: (decision: String, scope: String, progress: String)? {
        guard approvalDecision == .approved, executedAction == nil, let startedAt else { return nil }
        let who = decider.map { "Decided by \($0)." } ?? "No one decided it."
        return (NativeAppSecretRedactor.redactText("Approved: \(title)"),
                NativeAppSecretRedactor.redactText([who, grantWords].compactMap { $0 }.joined(separator: " ")),
                "Running since \(startedAt). The result shows here when it finishes.")
    }

    package static let deskClickReceiptOperation = "desk_click_approval"

    package var recordedExecutionResultClass: ChatToolOutcome.ExactResultClass? {
        guard let value = executedAction?.objectValue?["resultClass"] else { return nil }
        guard let raw = value.stringValue, let verdict = ChatToolOutcome.ExactResultClass(rawValue: raw) else { return .unknown }
        return verdict
    }

    public var executionResultClass: ChatToolOutcome.ExactResultClass {
        guard let executedAction else { return .unknown }
        let recorded = recordedExecutionResultClass
        if let recorded, recorded != .succeeded { return recorded }
        if let fields = executedAction.objectValue, fields["status"] == nil, fields["rowWritten"] == .bool(false) {
            switch fields["op"]?.stringValue {
            case "studio_canon_already_applied": return .succeeded
            case "studio_canon_refused": return .refused
            case "studio_canon_needs_agent_turn": return .unknown
            case "studio_canon_payload_unavailable": return .failed
            default: break
            }
        }
        if case .object(let execution) = executedAction,
           let op = execution["op"]?.stringValue, op == "chat_tool_approval_replay" || op == Self.deskClickReceiptOperation {
            if let recorded { return recorded }
            guard op == "chat_tool_approval_replay", let status = execution["status"] else { return .unknown }
            return ToolResult(.object(["status": status])).outcome
        }
        return ToolResult(executedAction).outcome
    }

    public var executionIsStopped: Bool {
        guard case .object(let execution)? = executedAction else { return false }
        return execution["status"] == .string("stopped")
    }

    public func matter(dataRoot: URL) -> Matter {
        let peer = payload.objectValue?["peer"]?.objectValue
        let peerCard = peer?["sources"]?.arrayValue?.contains { source in
            source.stringValue.map { !CapabilityLifecycle.ownerTrusts(dataRoot, $0) } == true && peer?["elevated"]?.arrayValue?.contains(source) == false
        } == true
        typealias Action = InboxActionVocabulary.ApprovalAction
        let shown: String?
        do { shown = try shownDigest() }
        catch {
            nativeLog("[approval] Approval %@ has no fingerprint, so an alert cannot decide it: %@", id, error.localizedDescription)
            shown = nil
        }
        return Matter(id: id, form: .ask, from: "approval", title: NativeAppSecretRedactor.redactText(title),
               summary: NativeAppSecretRedactor.redactText([readableAsk, peerCard && !state.isTerminal ? taskScope + "." : ""].filter { !$0.isEmpty }
                   .joined(separator: "\n")), words: NativeAppSecretRedactor.redactText(payloadPreview),
               symbol: "checkmark.shield.fill", badge: "APPROVAL", open: "approval:" + id,
               choices: payloadPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? []
                   : [.init(id: Action.approve.rawValue, label: peerCard ? "Just this" : "Approve", role: .primary)]
                     + (peerCard ? [.init(id: Action.approveTask.rawValue, label: "For this task")] : [])
                     + [.init(id: Action.reject.rawValue, label: "Decline", role: .destructive)],
               evidence: [.init(source: Matter.approvals, id: id)], shown: shown)
    }

    public struct PersonOrigin: Sendable {
        public let thread: Door?
        public let session: String?
    }

    public var personOrigin: PersonOrigin? {
        get throws {
            guard let fields = payload.objectValue,
                  fields["kind"] == .string("chat_tool_approval") || fields["kind"] == .string("agent_acp_live_approval"),
                  let value = fields["origin"] else { return nil }
            guard let origin = value.objectValue, let surface = origin["surface"]?.stringValue else {
                throw ApprovalInboxError.malformedResponse("approval \(id) has an unreadable origin")
            }
            func text(_ key: String) throws -> String? {
                guard let value = origin[key], value != .null else { return nil }
                guard let raw = value.stringValue else {
                    throw ApprovalInboxError.malformedResponse("approval \(id) has an unreadable origin \(key)")
                }
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty ? nil : clean
            }
            switch surface {
            case "telegram", "slack":
                guard origin["senderIsNotOwner"] != .bool(true), let destination = try text("destinationId") else {
                    return PersonOrigin(thread: nil, session: nil)
                }
                let thread = try text("threadId")
                return PersonOrigin(thread: surface == "telegram" ? .telegram(chat: destination, thread: thread)
                                    : .slack(channel: destination, thread: thread), session: nil)
            case "chat", "ios": return PersonOrigin(thread: nil, session: try text("sessionId"))
            default: return nil
            }
        }
    }

    func personDoors(dataRoot: URL, telegramDoor: () throws -> Door?) throws -> [Door] {
        let origin = try personOrigin
        return try Door.asking(thread: origin?.thread, unless: origin?.session, dataRoot: dataRoot, telegramDoor: telegramDoor)
    }

    private var receiptFields: [String: JSONValue] {
        var fields: [String: JSONValue] = if case .object(let fields)? = executedAction { fields } else { [:] }
        if fields["detail"] == nil, fields["op"] == .string("chat_tool_approval_replay"),
           case .string(let preview)? = fields["resultPreview"], !preview.hasPrefix("{"), !preview.hasPrefix("[") {
            fields["detail"] = .string(preview)
        }
        if fields["detail"] == nil, let executionDetail { fields["detail"] = .string(executionDetail) }
        return fields
    }

    public var decisionWords: String {
        let fields = receiptFields
        let words: String
        if case .object(let execution)? = executedAction,
           execution["op"] == .string("chat_tool_approval_replay") {
            let account = executionAccount
            let notRun = account == nil ? execution["not_run_status"] != nil : account == .notRun
            let preview = ChatToolOutcome.explanation(.object(fields)).map { (notRun ? " Why: " : " Result: ") + $0 } ?? ""
            words = (account?.words(executionResultClass.receipt.label) ?? "Nothing ran.") + preview
        } else if executedAction != nil {
            let value = JSONValue.object(fields)
            words = [ChatToolOutcome.explanation(value), ChatToolOutcome.remedy(value)]
                .compactMap { $0 }.joined(separator: " ")
        } else {
            words = executionDetail ?? (approvalDecision == nil ? payloadPreview
                : approvalDecision == .approved ? startedWords ?? "No result is recorded yet." : "Nothing ran.")
        }
        let outcomeLead: String?
        switch approvalDecision {
        case .denied: outcomeLead = "Declined"
        case .canceled where replacedBy != nil: outcomeLead = "Asked again"
        case .canceled: outcomeLead = "Decided by word"
        case .approved where executedAction == nil: outcomeLead = "Approved"
        case .approved:
            switch executionResultClass {
            case .succeeded: outcomeLead = "Done"
            case .failed: outcomeLead = "Failed"
            case .refused: outcomeLead = "Refused"
            case .cancelled: outcomeLead = "Stopped"
            case .timeout: outcomeLead = "Unknown: the approved action timed out; completion is unconfirmed"
            case .unknown: outcomeLead = "Unknown: the approved action's completion is unconfirmed"
            }
        case nil: outcomeLead = nil
        }
        var receipt: String
        if let takenBackWords {
            receipt = "Taken back: \(title). " + takenBackWords + (call == nil ? " " + words : " Nothing ran.")
        } else if let outcomeLead {
            let detail = words.trimmingCharacters(in: .whitespacesAndNewlines)
            let who = decider.map { "Decided by \($0)." } ?? "No one decided it."
            receipt = "\(outcomeLead): \(title). \(who) " + (grantWords.map { $0 + " " } ?? "")
                + (detail.isEmpty ? "No result detail was recorded." : detail) + (resultUnsaved ? " This result is not saved yet." : "")
        } else { receipt = words }
        return NativeAppSecretRedactor.redactText(receipt)
    }

    public enum ExecutionAccount: Sendable, Equatable {
        case notRun, startUnrecorded, effectUnconfirmed, ran

        public func words(_ outcome: String) -> String {
            switch self {
            case .notRun: "It did not run."
            case .startUnrecorded: "Whether it started is not recorded, so whether it changed anything is unconfirmed."
            case .effectUnconfirmed: "It started; whether it changed anything is unconfirmed."
            case .ran: "It ran: \(outcome)."
            }
        }
    }

    public var executionAccount: ExecutionAccount? {
        guard approvalDecision == .approved, case .object(let execution)? = executedAction else { return nil }
        let verdict = executionResultClass
        if verdict == .refused || execution["not_run_status"] != nil || execution["status"] == .string("blocked") { return .notRun }
        let op = execution["op"]?.stringValue
        if op == "chat_tool_approval_replay" || op == Self.deskClickReceiptOperation, execution["resultClass"] == nil { return .startUnrecorded }
        if verdict == .unknown || verdict == .timeout || ToolResult(.object(receiptFields)).effects == .unknown { return .effectUnconfirmed }
        return .ran
    }

    public var outcomeUnconfirmed: Bool {
        executionAccount == .startUnrecorded || executionAccount == .effectUnconfirmed
    }

    package func settled(as answer: InboxActionVocabulary.ApprovalAction) -> Bool {
        switch answer {
        case .approve: approvalDecision == .approved && scope != "task"
        case .approveTask: approvalDecision == .approved && scope == "task"
        case .reject: approvalDecision == .denied
        }
    }

    private var covers: [String]? {
        payload.objectValue?["peer"]?.objectValue?["covers"]?.arrayValue?.compactMap(\.stringValue)
    }

    private var taskScope: String {
        "“For this task” covers what " + (covers?.formatted(.list(type: .and)) ?? "the agents steering it")
            + (covers?.count == 1 ? " asks" : " ask") + " until this task ends, and my follow-up to this card. A new round asks you again"
    }

    public var grantWords: String? {
        guard approvalDecision == .approved else { return nil }
        if scope == "task" {
            return taskScope + (covers == nil ? ". Which later acts used it was not recorded." : ".")
        }
        let steered = payload.objectValue?["peer"]?.objectValue?["sources"]?.arrayValue?.isEmpty == false
        return steered ? "Just this: it covered this one call." : nil
    }

    public func decisionExperience(dataRoot: URL) -> Experience {
        decisionExperience(matter(dataRoot: dataRoot))
    }

    func decisionExperience(_ matter: Matter) -> Experience {
        let ref = Experience.Ref(source: Matter.approvals, id: id)
        var obligation = Experience.Obligation(to: "person")
        if approvalDecision != nil {
            obligation.phase = .accepted
            obligation.evidence = ref
        }
        let fields = receiptFields
        let applied: Bool
        let reply = ToolResult(.object(fields))
        if action == "rem.proposal", approvalDecision == .approved,
           fields["op"] == .string("rem_proposal_approve"), case .bool? = fields["growthAppended"],
           !reply.carriesFailureEvidence { applied = true } else { applied = false }
        let tone: PartFace.Tone = executionResultClass.isFailure ? .failed
            : approvalDecision == nil || (approvalDecision == .approved && executionResultClass == .unknown) ? .attention : .done
        let rowDetail = [matter.summary, resolutionProvenance?.messageAttribution].compactMap { $0 }.joined(separator: "\n")
        let row = PartFace.Row(id: id, title: matter.title, detail: NativeAppSecretRedactor.redactText(rowDetail), value: matter.badge, at: createdAt,
                               symbol: matter.symbol, tone: tone,
                               open: matter.open, actions: matter.choices)
        return Experience(id: id, kind: .decision, cause: cause.map { [$0] } ?? [], evidence: [ref],
                          outcome: approvalDecision.map { .init(domain: "approvals", status: $0.rawValue, at: resolvedAt) },
                          face: .init(words: decisionWords, artifacts: [], row: row, from: "approval", shown: matter.shown),
                          addressedTo: [ForPerson.person],
                          owes: ["decide": obligation],
                          claims: applied ? [.init(claim: "applied", evidence: [ref])] : [])
    }
    public var approvedBy: String? { approvalDecision == .approved ? decider : nil }
    public static let usersWordDecider = "the person's word in this conversation: "
    package static let askerIsOver = "asker is over"
    public var takenBack: Bool { approvalDecision == .canceled && replacedBy == nil && !decidedByPersonsWord }
    public var takenBackWords: String? {
        guard takenBack else { return nil }
        return switch decidedBy {
        case ApprovalInbox.sendStopped: "You stopped the message before answering."
        case ApprovalInbox.agentWithdrew: "I took the ask back before you answered."
        case "host call ended": "The run that asked ended before you answered."
        case "agent conversation ended": "The conversation that asked ended before you answered."
        case Self.askerIsOver: "What asked for it is over, so a yes would have done nothing."
        default: "The ask ended before you answered."
        }
    }
    public var decidedByPersonsWord: Bool {
        if case .local(let label)? = resolutionProvenance { return label.hasPrefix(Self.usersWordDecider) }
        return false
    }
    private var decisionOrigin: ApprovalResolutionProvenance? {
        resolutionProvenance ?? decidedBy.map(ApprovalResolutionProvenance.local)
    }
    package var excludesUserAnswer: Bool {
        takenBack || replacedBy != nil || isAgentsOwnDecision || decisionOrigin == .local(decidedBy: "full_mac_yolo")
    }
    public var decider: String? {
        guard approvalDecision != nil, !takenBack, let provenance = decisionOrigin else { return nil }
        let who = switch provenance {
        case .telegram: "you, by a tap in Telegram"
        case .signedIOS: "you, by a tap on your iPhone"
        case .userMessage(let sessionID, let messageID, let door):
            "you, by your message \(messageID) in conversation \(sessionID) through \(door.messageDoorName), carried out by the agent"
        case .local(decidedBy: "mac_ui"), .local(decidedBy: "local_desk_click"): "you, by a tap in the Mac app"
        case .local(decidedBy: "full_mac_yolo"): "the agent, under Full Mac"
        case .local(let label) where label.hasPrefix(Self.usersWordDecider):
            "you, by your own words in the conversation: " + String(label.dropFirst(Self.usersWordDecider.count))
        case .local(let label): isAgentsOwnDecision ? "the agent (\(label))" : label
        }
        guard let at = resolvedAt.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) else { return who }
        let clock = DateFormatter()
        clock.dateFormat = Calendar.current.isDateInToday(at) ? "HH:mm" : "MMM d, HH:mm"
        return "\(who), \(clock.string(from: at))"
    }
    package internal(set) var resultUnsaved = false
    public var chatContinuation: JSONValue? = nil
    public var runningSince: String? = nil
    public var chatCard: JSONValue? = nil

    public init(
        id: String,
        title: String,
        action: String,
        risk: String,
        reason: String,
        state: State,
        payload: JSONValue,
        payloadPreview: String,
        createdAt: String,
        lastRequestedAt: String? = nil,
        resolvedAt: String? = nil,
        decision: ApprovalDecision? = nil,
        decidedBy: String? = nil,
        resolutionProvenance: ApprovalResolutionProvenance? = nil,
        remoteResolvable: Bool,
        localOnly: Bool,
        executedAction: JSONValue? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.recordedTitle = title
        self.action = action
        self.risk = risk
        self.reason = reason
        self.state = state
        self.payload = payload
        self.recordedPayloadPreview = payloadPreview
        self.createdAt = createdAt
        self.lastRequestedAt = lastRequestedAt
        self.resolvedAt = resolvedAt
        self.approvalDecision = decision
        self.decidedBy = decidedBy
        self.resolutionProvenance = resolutionProvenance
        self.remoteResolvable = remoteResolvable
        self.localOnly = localOnly
        self.executedAction = executedAction
        self.executionDetail = detail
    }
}

extension ApprovalRecord {
    public var chatOriginSessionId: String? {
        guard case .object(let fields) = payload,
              case .string(let kind)? = fields["kind"],
              kind == "chat_tool_approval" || kind == "agent_acp_live_approval",
              case .object(let origin)? = fields["origin"],
              case .string(let sessionId)? = origin["sessionId"] else { return nil }
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var isAgentsOwnDecision: Bool { action == "studio.canon" }

    public var chatCardSessionId: String? {
        guard case .object(let card)? = chatCard, case .string(let id)? = card["sessionId"],
              !id.isEmpty else { return nil }
        return id
    }

}

extension ApprovalRecord {
    public init?(json: JSONValue) {
        guard case .object(let obj) = json else { return nil }
        guard case .string(let savedID)? = obj["id"], !savedID.isEmpty,
              case .string(let title)? = obj["title"], !title.isEmpty,
              case .string(let action)? = obj["action"], !action.isEmpty,
              case .string(let risk)? = obj["risk"],
              case .string(let reason)? = obj["reason"],
              case .object(let payload)? = obj["payload"],
              case .string(let preview)? = obj["payloadPreview"],
              case .string(let created)? = obj["createdAt"],
              NativeTimestampFormat.parseISO8601FractionalFirst(created) != nil,
              case .bool(let remoteResolvable)? = obj["remoteResolvable"],
              case .bool(let localOnly)? = obj["localOnly"],
              case .string(let status)? = obj["status"], let state = State(rawValue: status)
        else { return nil }
        for key in ["lastRequestedAt", "decidedBy", "detail", "cause", "replacedBy"] {
            if let value = obj[key] {
                guard case .string = value else { return nil }
            }
        }
        if case .string(let last)? = obj["lastRequestedAt"],
           NativeTimestampFormat.parseISO8601FractionalFirst(last) == nil { return nil }
        for key in ["executedAction", "chatContinuation", "chatCard"] {
            if let value = obj[key] {
                guard case .object = value else { return nil }
            }
        }
        let decision: ApprovalDecision?
        let provenance = obj["resolutionProvenance"].flatMap(ApprovalResolutionProvenance.init(json:))
        if !state.isTerminal {
            guard obj["decision"] == .null, obj["resolvedAt"] == .null,
                  obj["decidedBy"] == nil, obj["resolutionProvenance"] == nil else { return nil }
            decision = nil
        } else {
            guard case .string(let rawDecision)? = obj["decision"], let decoded = ApprovalDecision(rawValue: rawDecision),
                  case .string(let resolved)? = obj["resolvedAt"],
                  NativeTimestampFormat.parseISO8601FractionalFirst(resolved) != nil,
                  case .string(let decider)? = obj["decidedBy"], !decider.isEmpty,
                  let provenance, provenance.decidedBy == decider else { return nil }
            decision = decoded
        }
        self.id = savedID
        self.recordedTitle = title
        self.action = action
        self.risk = risk
        self.reason = reason
        self.state = state
        self.payload = .object(payload)
        self.recordedPayloadPreview = preview
        self.createdAt = created
        self.lastRequestedAt = obj["lastRequestedAt"]?.stringValue
        self.resolvedAt = obj["resolvedAt"]?.stringValue
        self.approvalDecision = decision
        self.scope = obj["scope"]?.stringValue
        self.decidedBy = obj["decidedBy"]?.stringValue
        self.resolutionProvenance = provenance
        self.remoteResolvable = remoteResolvable
        self.localOnly = localOnly
        self.executedAction = obj["executedAction"]
        self.executionDetail = obj["detail"]?.stringValue
        self.cause = obj["cause"]?.stringValue
        self.replacedBy = obj["replacedBy"]?.stringValue
        self.chatContinuation = obj["chatContinuation"]
        self.chatCard = obj["chatCard"]
        self.runningSince = obj["running_since"]?.stringValue
    }

    public func toJSON(forStorage: Bool = false) -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(forStorage ? recordedTitle : title),
            "action": .string(action),
            "risk": .string(risk),
            "reason": .string(reason),
            "status": .string(status),
            "payload": payload,
            "payloadPreview": .string(forStorage ? recordedPayloadPreview : payloadPreview),
            "createdAt": .string(createdAt),
            "remoteResolvable": .bool(remoteResolvable),
            "localOnly": .bool(localOnly),
        ]
        if let lastRequestedAt {
            obj["lastRequestedAt"] = .string(lastRequestedAt)
        }
        obj["resolvedAt"] = resolvedAt.map(JSONValue.string) ?? .null
        obj["decision"] = decision.map(JSONValue.string) ?? .null
        obj["scope"] = scope.map(JSONValue.string)
        if let decidedBy {
            obj["decidedBy"] = .string(decidedBy)
        }
        if let resolutionProvenance {
            obj["resolutionProvenance"] = resolutionProvenance.toJSON()
        }
        if let ea = executedAction {
            obj["executedAction"] = ea
        }
        if let cause { obj["cause"] = .string(cause) }
        if let replacedBy { obj["replacedBy"] = .string(replacedBy) }
        if let d = detail {
            obj["detail"] = .string(d)
        }
        if let chatContinuation { obj["chatContinuation"] = chatContinuation }
        if let chatCard { obj["chatCard"] = chatCard }
        if let runningSince { obj["running_since"] = .string(runningSince) }
        return .object(obj)
    }
}
