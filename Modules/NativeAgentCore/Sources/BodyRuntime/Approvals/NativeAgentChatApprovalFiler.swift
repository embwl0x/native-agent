import SenseCore
import Foundation
import MacNerves
import MindCore
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeAgentChatApprovalFiler.swift` | File chat approval requests, with exact peer attribution and the names of the agents they are about as they were known then |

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
    ) async throws -> FiledApproval {
        let request = Self.requestPayload(toolName: toolName, surface: surface, payload: payload, turn: turn)
        let record = try await fileRequest(request, reason: reason, turn: turn)
        return .pending(id: record.id, location: "Mac chat or on your phone")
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
        if toolName == "move_file", let putBack = turn[TrashReturn.self] { request["undoReceipt"] = .string(putBack.receipt) }
        request["peer"] = PeerDataTaint.carriedRecord(turn: turn, surface: surface)
        request["fileAccess"] = turn.fileAccess.map(JSONValue.string) ?? .null
        request["fileAccessCeiling"] = turn.fileAccessCeiling.jsonValue
        request["hostCallID"] = turn.hostCallID.map { .string($0.uuidString) }
        request["telegram"] = telegram
        return .object(request)
    }

    func fileRequest(_ requestPayload: JSONValue, reason: String, turn: Turn) async throws -> ApprovalRecord {
        guard case .object(var request) = requestPayload,
              case .string(let toolName)? = request["toolName"],
              case .string(let surface)? = request["surface"],
              case .object? = request["origin"] else { preconditionFailure("Invalid chat approval request") }
        var names = ApprovalWords.agentIDs(in: request["input"]).reduce(into: [String: JSONValue]()) { names, id in
            names[id] = PeerDataTaint.sourceName(dataRoot, id).map(JSONValue.string)
        }
        if ToolActivityPresentation.knownTitle(toolName) == nil, let ability = (try? AbilityStore(dataRoot: dataRoot).selectedPart(toolName))?.row {
            let purpose = ToolActivityPresentation.acting(ability["description"]?.stringValue ?? "")
            names[toolName] = .string("Run my ability “\(ability["name"]?.stringValue ?? toolName)”" + (purpose.isEmpty ? "" : " (\(purpose))"))
        }
        if !names.isEmpty { request["names"] = .object(names) }
        if case .object(var peer)? = request["peer"] {
            let steer = try PeerDataTaint.steer(in: request["peer"])
            let covers = steer.sources.filter { !steer.elevated.contains($0) && !PeerDataTaint.ownerTrusts(dataRoot, $0) }
                .map { PeerDataTaint.sourceName(dataRoot, $0) ?? $0 }
            if !covers.isEmpty { peer["covers"] = .array(covers.map(JSONValue.string)) }
            request["peer"] = .object(peer)
        }
        let words = ApprovalWords.call(tool: toolName, input: request["input"], names: names)
        let inbox = ApprovalInbox(root: dataRoot)
        return try await inbox.create(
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
                "payload": .object(request),
                "payloadPreview": .string(words.says),
                "remoteResolvable": .bool(true),
                "localOnly": .bool(false),
            ]),
            turn: turn)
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
}
