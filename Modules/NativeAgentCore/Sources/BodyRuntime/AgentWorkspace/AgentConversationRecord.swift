import Foundation
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `AgentConversationRecord.swift` | Retain conversation and send evidence |


public struct AgentConversationRecord: Codable, Sendable, Equatable {
    public var retainedReply: (text: String, resultID: UUID?)? {
        guard case .object(let value)? = receipt else { return nil }
        for key in ["reply", "answer"] {
            if case .string(let text)? = value[key], !text.isEmpty {
                let id: UUID? = if case .string(let id)? = value["entry_id"] ?? value["message_id"] { UUID(uuidString: id) } else { nil }
                return (text, id)
            }
        }
        return nil
    }

    /// The receipt owns send outcome; failed dispatch outranks cached executor progress.
    public var sendEvidence: [String: JSONValue] { Self.sendEvidence(receipt) }

    public static func sendEvidence(_ receipt: JSONValue?) -> [String: JSONValue] {
        JSONValue.objectOrEmpty(receipt)
    }

    public var sendFailed: Bool { Self.failedSend(sendEvidence) }

    public var sendStatus: String {
        let evidence = sendEvidence
        if sendFailed { return "failed" }
        if case .string(let status)? = evidence["run_status"] ?? evidence["status"] ?? evidence["state"] { return status }
        return phase
    }

    public static func approvalWaits(_ status: String) -> Bool {
        ["waiting_approval", "waiting_for_approval", "waiting for approval", "approval_filed", "approval_required"].contains(status)
    }

    private static func failedSend(_ fields: [String: JSONValue]) -> Bool {
        let status = fields["status"]?.stringValue ?? ""
        if fields["run_status"] == .string("observation_unavailable")
            || status == "observation_unavailable" { return false }
        // An approval or a held message has not failed dispatch.
        if ["held", "delivering"].contains(status) || approvalWaits(status) { return false }
        let reply = ToolResult(.object(fields.filter { $0.key != "result" }))
        return fields["sent"] == .bool(false) || [.failed, .refused].contains(reply.outcome)
            || fields["execution_error"]?.stringValue?.isEmpty == false
            || status == "invalid_arguments"
            || ["failed", "error"].contains(fields["run_status"]?.stringValue ?? "")
    }

    public var sendReceipt: JSONValue? {
        guard phase != "sending", sendFailed, case .object(var fields)? = receipt else { return receipt }
        fields["status"] = .string("failed")
        fields["delivery"] = .string("failed")
        if fields["sent"] == .bool(false) { fields["delivered"] = .bool(false) }
        if fields["run_status"] != nil { fields["run_status"] = .string("failed") }
        return .object(fields)
    }

    public var lifeID: String?
    public var id: String
    public var scopeSessionID: String
    public var agent: String
    public var name: String
    public var label: String
    public var conversationID: String?
    public var readInput: [String: JSONValue]?
    public var receipt: JSONValue?
    public var phase: String
    public var operationID: String
    public var updatedAt: Date
    public var sourceSurface: String
    public var operationStartedAt: Date?
    public var automaticRead: Bool = false
    public var deliveryState: String?
    public var deliveryRunID: String?
    /// Deadline for an eligible automatic read or delivery, not a reply lifetime.
    public var nextReadAt: Date?
    public var peerRouteFingerprint: String?
    public var replyRoute: [String: String]?
    public var selected: Bool = false
    public var exchanges: [AgentConversationExchange]?
    /// Retain unsettled transcript states until the send's own row carries the evidence (`Entry.state`).
    public var releasing: [AgentConversationExchange]?
    /// The current send was typed by the user in the contact's thread, so its answer settles here and never starts an agent turn.
    public var personInitiated: Bool?
    /// Fix reply expectation at send time; an omitted sender choice means true.
    public var expectsReply: Bool?
    public var queued: [AgentConversationQueued]?
    /// Commit terminal transitions with the conversation that removes them.
    public var settledObligations: [String: [String: Experience.Obligation]]?
    public var stop: AgentConversationStop?
    /// The queued message owns the thread until its send begins.
    public var queueReservation: String?
    /// Already-returned settlements are not arrivals; a later change on the same send still is.
    public var shownInline: String?
    public var notice: AgentConversationNotice?
    public var takenName: Bool?

    package init(id: String,
                 scopeSessionID: String,
                 agent: String,
                 name: String,
                 label: String,
                 conversationID: String? = nil,
                 readInput: [String: JSONValue]? = nil,
                 receipt: JSONValue? = nil,
                 phase: String,
                 operationID: String,
                 updatedAt: Date,
                 sourceSurface: String,
                 operationStartedAt: Date? = nil,
                 automaticRead: Bool = false,
                 deliveryState: String? = nil,
                 deliveryRunID: String? = nil,
                 nextReadAt: Date? = nil,
                 peerRouteFingerprint: String? = nil,
                 replyRoute: [String: String]? = nil,
                 selected: Bool = false,
                 exchanges: [AgentConversationExchange]? = nil,
                 personInitiated: Bool? = nil,
                 expectsReply: Bool? = nil,
                 queued: [AgentConversationQueued]? = nil,
                 stop: AgentConversationStop? = nil,
                 queueReservation: String? = nil,
                 shownInline: String? = nil,
                 notice: AgentConversationNotice? = nil) {
        self.id = id
        self.scopeSessionID = scopeSessionID
        self.agent = agent
        self.name = name
        self.label = label
        self.conversationID = conversationID
        self.readInput = readInput
        self.receipt = receipt
        self.phase = phase
        self.operationID = operationID
        self.updatedAt = updatedAt
        self.sourceSurface = sourceSurface
        self.operationStartedAt = operationStartedAt
        self.automaticRead = automaticRead
        self.deliveryState = deliveryState
        self.deliveryRunID = deliveryRunID
        self.nextReadAt = nextReadAt
        self.peerRouteFingerprint = peerRouteFingerprint
        self.replyRoute = replyRoute
        self.selected = selected
        self.exchanges = exchanges
        self.personInitiated = personInitiated
        self.expectsReply = expectsReply
        self.queued = queued
        self.stop = stop
        self.queueReservation = queueReservation
        self.shownInline = shownInline
        self.notice = notice
    }

}
