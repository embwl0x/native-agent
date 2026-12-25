import Foundation
import NativeAgentShared
import Security
// Blueprint: | `ChatHeld+Earlier.swift` | What iPhone 0.6.28 kept under separate keys, read once into the one record and removed: waiting messages wait on, one the Mac never confirmed is looked for in the conversation when the current pairing's own list says it was sent there and otherwise waits for a tap, one the Mac called too old waits for the user, and what only its mailbox needed goes |

extension ChatHeld {
    private enum EarlierKey: String, CaseIterable {
        case outgoing = "NativeAgentMobile.chatQueuedSends.v1"
        case exchanges = "NativeAgentMobile.chatPendingExchanges.v1"
        case paused = "NativeAgentMobile.chatPausedQueueSessions.v1"
        case shares = "NativeAgentMobile.importedShareIDs.v2"
        case olderShares = "NativeAgentMobile.importedShareIDs"
        case unverified = "mobile.icloud.unverifiedRecords.v1"
        case keyVersion = "mobile.pairing.knownSecretVersion"
    }
    private static let unacceptedKey = "mobile.icloud.unaccepted."

    init(earlier defaults: UserDefaults) throws {
        func saved<Value: Decodable>(_ type: [Value].Type, _ key: EarlierKey) throws -> [Value] {
            try MobileLocalStorage.restore(type, key: key.rawValue, defaults: defaults) ?? []
        }
        outgoing = try saved([EarlierSend].self, .outgoing).map(\.now)
        let exchanges = try saved([EarlierExchange].self, .exchanges)
        let key = exchanges.isEmpty ? nil : try Self.pairingKey(), pairing = BridgeMessage.pairingFingerprint(key) ?? ""
        let sent = key.flatMap { defaults.dictionary(forKey: Self.unacceptedKey + SHA256Hex.of($0)) as? [String: String] } ?? [:]
        for exchange in exchanges {
            exchange.settle(into: &outgoing, pairing: sent.values.contains(exchange.correlationID) ? pairing : "")
        }
        importedShares = try saved([String].self, .shares)
        let paused = Set(defaults.stringArray(forKey: EarlierKey.paused.rawValue) ?? [])
        for index in outgoing.indices where outgoing[index].reached == .waiting && outgoing[index].stopped == nil
            && paused.contains(ChatStore.cleanSessionID(outgoing[index].sessionID) ?? ChatStore.nilQueueSessionKey) {
            outgoing[index].stopped = OutgoingStop(cause: .user)
        }
    }

    static func removeEarlier(from defaults: UserDefaults) {
        for key in EarlierKey.allCases where defaults.object(forKey: key.rawValue) != nil { defaults.removeObject(forKey: key.rawValue) }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(unacceptedKey) { defaults.removeObject(forKey: key) }
        for ledger in ["seen-mac-records.json", "failing-mac-records.json"] {
            try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: ledger))
        }
    }

    private static func pairingKey() throws -> Data? {
        let held = SharedPairingKey.held()
        guard held.status == errSecSuccess || held.status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(held.status))
        }
        return held.key
    }
}

private struct EarlierSend: Decodable {
    private enum CodingKeys: String, CodingKey { case steeringFailure, awaitingSteerOutcome }

    let now: OutgoingSend

    init(from decoder: Decoder) throws {
        var send = try OutgoingSend(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try c.decodeIfPresent(Bool.self, forKey: .awaitingSteerOutcome) == true { send.reached = .accepted }
        send.stopped = try c.decodeIfPresent(String.self, forKey: .steeringFailure).map { OutgoingStop(cause: .mac, detail: $0) }
        now = send
    }
}

private struct EarlierExchange: Decodable {
    struct Request: Decodable {
        let text: String
        let controls: ChatRuntimeControls
        let attachments: [MultimodalAttachment]
        let suppressRemoteUserAppend: Bool?
        let replacementAssistantMessageID: UUID?
    }
    struct Refusal: Decodable {}

    let correlationID: String
    let sessionID: String?
    let updatedAt: Date
    let acknowledged: Bool
    let expiredRequest: Refusal?
    let request: Request

    func settle(into sends: inout [OutgoingSend], pairing: String) {
        guard let id = UUID(uuidString: correlationID) else { return }
        let waiting = sends.firstIndex { $0.id == id }
        guard !acknowledged || expiredRequest != nil else {
            if let waiting { sends.remove(at: waiting) }
            return
        }
        var send = waiting.map { sends[$0] } ?? OutgoingSend(
            id: id, sessionID: sessionID, text: request.text, controls: request.controls, attachments: request.attachments,
            createdAt: updatedAt, pairingFingerprint: pairing, suppressRemoteUserAppend: request.suppressRemoteUserAppend == true,
            replacementAssistantMessageID: request.replacementAssistantMessageID)
        if expiredRequest != nil {
            send = send.anew()
            send.stopped = OutgoingStop(cause: .user)
        } else if send.sessionID != nil {
            send.reached = .accepted
        }
        if let waiting { sends[waiting] = send } else { sends.append(send) }
    }
}
