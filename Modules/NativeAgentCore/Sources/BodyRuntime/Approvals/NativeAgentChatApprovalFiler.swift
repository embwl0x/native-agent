import SenseCore
import Foundation
import MacNerves
import MindCore
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeAgentChatApprovalFiler.swift` | File chat approval requests and retain exact peer attribution. |

public actor NativeAgentChatApprovalFiler: NonBlockingApprovalFiler {
    private let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public func fileApprovalRequest(
        toolName: String,
        surface: String,
        payload: JSONValue,
        reason: String,
        turn: Turn
    ) async throws -> String {
        try await fileRequest(Self.requestPayload(toolName: toolName, surface: surface, payload: payload, turn: turn),
                              reason: reason, turn: turn).id
    }

    nonisolated static func requestPayload(toolName: String, surface: String, payload: JSONValue,
                                           turn: Turn, telegram: JSONValue? = nil) -> JSONValue {
        let payload = MacInjectionArgRedaction.redactedPayload(tool: toolName, payload: payload, turn: turn)
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        var request: [String: JSONValue] = [
            "kind": .string("chat_tool_approval"),
            "toolName": .string(toolName),
            "surface": .string(surface),
            "input": payload,
            "origin": envelope.persistedApprovalOrigin(sessionID: turn.verifiedSessionID),
        ]
        request["peer"] = PeerDataTaint.carriedRecord(turn: turn, surface: surface)
        request["fileAccess"] = turn.fileAccess.map(JSONValue.string) ?? .null
        request["fileAccessCeiling"] = turn.fileAccessCeiling.jsonValue
        request["hostCallID"] = turn.hostCallID.map { .string($0.uuidString) }
        request["telegram"] = telegram
        return .object(request)
    }

    func fileRequest(_ requestPayload: JSONValue, reason: String, turn: Turn) async throws -> ApprovalRecord {
        guard case .object(let request) = requestPayload,
              case .string(let toolName)? = request["toolName"],
              case .string(let surface)? = request["surface"],
              case .object? = request["origin"] else { preconditionFailure("Invalid chat approval request") }
        let words = ApprovalWords.call(tool: toolName, input: request["input"])
        let inbox = ApprovalInbox(root: dataRoot)
        let outcome = try await inbox.createOrTouchPending(
            .object([
                "title": .string(Self.approvalTitle(
                    act: words.act,
                    requester: try Self.peerRequesterName(
                        surface: surface,
                        peerID: PeerDataTaint.attestedPeerID(turn: turn),
                        dataRoot: dataRoot
                    )
                )),
                "action": .string(toolName),
                "risk": .string("confirm"),
                "reason": .string(reason),
                "payload": requestPayload,
                "payloadPreview": .string(words.says),
                "remoteResolvable": .bool(true),
                "localOnly": .bool(false),
            ]),
            turn: turn, matchesPending: { payload in Self.isSameRequest(payload, requestPayload) }
        )
        return outcome.record
    }

    public static func peerRequesterName(surface: String, peerID: String?, dataRoot: URL) throws -> String? {
        guard PeerTurnEffectPolicy.isPeerBridge(surface: surface),
              let peerID, !peerID.isEmpty,
              let peer = try AgentPeerStore(dataRoot: dataRoot).list()
                .first(where: { $0.id == peerID })
        else { return nil }
        let name = peer.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    public static func approvalTitle(act: String, requester: String?) -> String {
        guard let requester, !requester.isEmpty else { return act }
        return requester + ApprovalRecord.askerSeparator + act
    }

    public static func requester(inTitle title: String) -> String? {
        guard let range = title.range(of: ApprovalRecord.askerSeparator, options: .backwards) else { return nil }
        let who = title[title.startIndex..<range.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return who.isEmpty ? nil : who
    }

    private static func attributionFree(_ origin: JSONValue?) -> JSONValue? {
        guard case .object(var fields)? = origin else { return origin }
        fields["answerExperienceID"] = nil
        fields["workIdentity"] = nil
        return .object(fields.filter { $0.value != .null })
    }

    nonisolated static func isSameRequest(_ lhs: JSONValue, _ rhs: JSONValue) -> Bool {
        guard case .object(let left) = lhs, case .object(let right) = rhs,
              left["kind"] == .string("chat_tool_approval") else { return false }
        return left["kind"] == right["kind"]
            && left["toolName"] == right["toolName"]
            && left["surface"] == right["surface"]
            && left["input"] == right["input"]
            && left["telegram"] == right["telegram"]
            && attributionFree(left["origin"]) == attributionFree(right["origin"])
            && left["peer"] == right["peer"]
            && left["hostCallID"] == right["hostCallID"]
            && left["fileAccess"] == right["fileAccess"]
            && left["fileAccessCeiling"] == right["fileAccessCeiling"]
    }

    public func pendingApprovalResult(
        id: String,
        toolName: String,
        surface: String,
        reason: String
    ) async -> JSONValue {
        return ToolNotRunStatus.approvalFiled.reporting(.object([
            "status": .string("waiting_approval"),
            "approvalId": .string(id),
            "tool": .string(toolName),
            "surface": .string(surface),
            "reason": .string(reason),
        ]))
    }
}
