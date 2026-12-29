import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `OutgoingSend.swift` | What the user wrote here, its local save receipt kept only in memory, and what waits until the Mac has it: the pairing and conversation it was made for, what they held, the exact envelope that may already be in iCloud, how far it got, why it stopped and whether they took it back; only a confirmed withdrawal of an existing message releases its id |

struct OutgoingSend: Identifiable, Sendable {
    enum Reached: String, Codable, Sendable { case waiting, leaving, accepted, taken, marked }

    enum Pull: String, Codable, Sendable { case aside, away, again }

    @MainActor @Observable final class Receipt {
        var saved = false
        nonisolated init() {}
    }

    enum Withdrawal { case saving, failed }
    var withdrawal: Withdrawal?
    var missingFile = false
    var preparing = false
    var withdrawn = false
    var stopFiled = false
    var removingHere: Bool { pull == .away && !mayBeInCloud }

    private(set) var receipt = Receipt()
    private(set) var id: UUID
    var sessionID: String?
    let text: String
    var handed: String? = nil
    var inHand: InHand? = nil
    var viewpoint: MessageViewpoint? = nil
    let controls: ChatRuntimeControls
    var attachments: [MultimodalAttachment]
    let createdAt: Date
    var preparedMessage: BridgeMessage? = nil
    let pairingFingerprint: String
    var suppressRemoteUserAppend: Bool = false
    var replacementAssistantMessageID: UUID? = nil
    var reached: Reached = .waiting
    var stopped: OutgoingStop? = nil
    var retryAfter: Date? = nil
    var awaitingContact = false
    var duringReply: ZoneMessage.During = .waits
    var isBehind = false
    var pull: Pull? = nil

    @MainActor var isKept: Bool { receipt.saved && !missingFile }

    var preview: String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty, let handed { return InHand.handedFromPhone(handed).shown }
        if !clean.isEmpty { return clean }
        return attachments.count == 1 ? "One attachment" : "\(attachments.count) attachments"
    }

    var subject: String {
        guard let first = attachments.first else { return "your last message" }
        if attachments.count > 1 { return "the attachments" }
        return first.type == "image" ? "the photo" : first.type == "audio" ? "the recording" : "the file"
    }

    var waitsItsTurn: Bool { isBehind && reached != .taken }

    var isSetDown: Bool { stopped?.cause == .user }

    var isHeldBack: Bool { pull == .aside || pull == .away }

    var mayBeInCloud: Bool { reached != .waiting || preparedMessage != nil }

    var deliveryUnconfirmed: Bool { reached == .leaving && stopped?.mayHaveArrived == true }

    mutating func savingWithdrawal() {
        receipt = Receipt()
        withdrawal = .saving
        awaitingContact = false
    }

    mutating func releaseBytes() {
        attachments = attachments.map(\.withoutBytes)
        preparedMessage = preparedMessage.map { $0.carrying($0.attachments?.map(\.withoutBytes)) }
    }

    mutating func stop(_ stop: OutgoingStop) {
        if stopped?.cause != .user { stopped = stop }
    }

    func anew() -> OutgoingSend {
        var row = self
        row.id = UUID()
        row.receipt = Receipt()
        row.preparedMessage = nil
        row.withdrawn = false
        row.stopFiled = false
        row.reached = .waiting
        row.pull = nil
        row.awaitingContact = false
        return row
    }
}

extension OutgoingSend: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, sessionID, text, handed, inHand, viewpoint, controls, attachments, createdAt, preparedMessage, pairingFingerprint,
             suppressRemoteUserAppend, replacementAssistantMessageID, reached, stopped, retryAfter, awaitingContact, duringReply, isBehind, pull, withdrawn, stopFiled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        text = try c.decode(String.self, forKey: .text)
        handed = try c.decodeIfPresent(String.self, forKey: .handed)
        viewpoint = try? c.decodeIfPresent(MessageViewpoint.self, forKey: .viewpoint)
        inHand = try c.decodeIfPresent(InHand.self, forKey: .inHand)
        controls = try c.decode(ChatRuntimeControls.self, forKey: .controls)
        attachments = try c.decodeIfPresent([MultimodalAttachment].self, forKey: .attachments) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        preparedMessage = try c.decodeIfPresent(BridgeMessage.self, forKey: .preparedMessage)
        pairingFingerprint = try c.decodeIfPresent(String.self, forKey: .pairingFingerprint) ?? ""
        suppressRemoteUserAppend = try c.decodeIfPresent(Bool.self, forKey: .suppressRemoteUserAppend) ?? false
        replacementAssistantMessageID = try c.decodeIfPresent(UUID.self, forKey: .replacementAssistantMessageID)
        duringReply = try c.decodeIfPresent(ZoneMessage.During.self, forKey: .duringReply) ?? .waits
        isBehind = try c.decodeIfPresent(Bool.self, forKey: .isBehind) ?? false
        stopFiled = try c.decodeIfPresent(Bool.self, forKey: .stopFiled) ?? false
        withdrawn = try c.decodeIfPresent(Bool.self, forKey: .withdrawn) ?? false
        pull = try c.decodeIfPresent(Pull.self, forKey: .pull)
        reached = try c.decodeIfPresent(Reached.self, forKey: .reached) ?? .waiting
        if pull != nil, reached == .waiting { reached = .leaving }
        stopped = try c.decodeIfPresent(OutgoingStop.self, forKey: .stopped)
        retryAfter = try c.decodeIfPresent(Date.self, forKey: .retryAfter)
        awaitingContact = try c.decodeIfPresent(Bool.self, forKey: .awaitingContact) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(sessionID, forKey: .sessionID)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(handed, forKey: .handed)
        try c.encodeIfPresent(inHand, forKey: .inHand)
        try c.encodeIfPresent(viewpoint, forKey: .viewpoint)
        try c.encode(controls, forKey: .controls)
        try c.encode(attachments.map(\.withoutBytes), forKey: .attachments)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(preparedMessage.map { $0.carrying($0.attachments?.map(\.withoutBytes)) }, forKey: .preparedMessage)
        try c.encode(pairingFingerprint, forKey: .pairingFingerprint)
        try c.encode(suppressRemoteUserAppend, forKey: .suppressRemoteUserAppend)
        try c.encodeIfPresent(replacementAssistantMessageID, forKey: .replacementAssistantMessageID)
        try c.encode(reached, forKey: .reached)
        try c.encodeIfPresent(stopped, forKey: .stopped)
        try c.encodeIfPresent(retryAfter, forKey: .retryAfter)
        if awaitingContact { try c.encode(true, forKey: .awaitingContact) }
        try c.encode(duringReply, forKey: .duringReply)
        try c.encode(isBehind, forKey: .isBehind)
        if stopFiled { try c.encode(true, forKey: .stopFiled) }
        if withdrawn { try c.encode(true, forKey: .withdrawn) }
        try c.encodeIfPresent(pull, forKey: .pull)
    }
}
