import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentLocalHealth.swift` | Each contact's exact local health evidence, one kept value |

public struct AgentLocalHealth: Codable, Sendable, Equatable {
    public static func isRecent(_ at: Date) -> Bool { Date().timeIntervalSince(at) < 600 }
    private var observedStatus: String?
    private var observedDetail: String
    private var presence: String? = nil
    private var presenceWords: String? = nil
    public var presenceStatus: String? { presence }
    public var presenceDetail: String? { presenceWords }
    private var installed: Bool? = nil
    private var authenticationRequired: Bool? = nil
    private var availability: String {
        guard let installed else { return "unchecked" }
        if !installed { return "unavailable" }
        if authenticationRequired == true, !authenticated { return "signed_out" }
        return lastGoodAt == nil ? "installed" : "ready"
    }
    public var status: String {
        get { presenceStatus ?? replyStatus }
        set { observedStatus = newValue }
    }
    public var replyStatus: String { observedStatus ?? availability }
    public var replyDetail: String {
        observedDetail.isEmpty ? (availability == "installed" ? "Installed; no reply proven yet" : availability == "ready" ? "Ready" : "") : observedDetail
    }
    public var detail: String {
        get { presenceDetail ?? replyDetail }
        set { observedDetail = newValue }
    }
    public var checkedAt: Date
    public var authenticated: Bool
    public var failureOperation: String?
    public var brokenSince: Date?
    public var lastGoodAt: Date?
    public var repairAttemptedAt: Date?
    public var repairDetail: String?
    public var repairFor: String?

    private enum CodingKeys: String, CodingKey {
        case observedStatus = "status", observedDetail = "detail"
        case installed, authenticationRequired, checkedAt, authenticated, failureOperation, brokenSince, lastGoodAt, repairAttemptedAt, repairDetail, repairFor
    }

    public init(status: String, detail: String, checkedAt: Date, authenticated: Bool) {
        self.observedStatus = status; self.observedDetail = detail; self.checkedAt = checkedAt; self.authenticated = authenticated
    }

    public mutating func present(_ presence: Self) {
        self.presence = presence.status
        presenceWords = presence.detail
    }

    public mutating func retainReplyEvidence() {
        guard !sticky, let observedStatus, observedStatus != "unknown" else { return }
        installed = ["ready", "installed", "signed_out"].contains(observedStatus) ? true : observedStatus == "unavailable" ? false : nil
        authenticationRequired = observedStatus == "signed_out" || authenticated
        if !["signed_out", "unavailable"].contains(observedStatus) { observedDetail = "" }
        self.observedStatus = nil
    }

    public static func url(_ root: URL) -> URL { root.appendingPathComponent("agents/local-health.json") }
    static func saved(_ root: URL) -> Kept<[String: Self]> { .at(url(root), empty: [:], form: .json()) }
    public static func checkedRead(_ root: URL) throws -> [String: Self] { try saved(root).read(.startOver) }
    public var sticky: Bool { brokenSince != nil || ["not_reached", "unverified", "interrupted", "stalled", "no_reply_by_deadline"].contains(observedStatus
        ?? "") }
    public var current: Bool { presenceStatus != nil || sticky || Self.isRecent(checkedAt) }
    public var word: String? {
        guard current else { return nil }
        let text = status.replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    public var problemWord: String? {
        guard problem != nil else { return nil }
        let text = (observedStatus ?? availability).replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    public var isBroken: Bool { problem != nil && ["broken", "signed_out", "unavailable"].contains(observedStatus ?? availability) }
    public static let presenceStatuses: Set<String> = ["waiting", "inbound_only", "live"]
    public var problem: String? {
        current && !(["ready", "installed", "live", "unchecked"] + Self.presenceStatuses).contains(observedStatus ?? availability)
            ? observedDetail + (repairDetail.map { " " + $0 } ?? "") : nil
    }

    public var projection: JSONValue {
        .object(["status": .string(replyStatus), "detail": .string(problem ?? replyDetail),
            "since": brokenSince.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
            "last_good": lastGoodAt.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
            "repair_at": repairAttemptedAt.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
            "repair": repairDetail.map(JSONValue.string) ?? .null])
    }

    public func resolves(_ record: AgentConversationRecord) -> Bool {
        guard current, authenticated, checkedAt >= record.updatedAt, record.phase == "attention",
              failureOperation == record.operationID else { return false }
        return record.sendEvidence["needs_authentication"] == .bool(true)
    }

}
