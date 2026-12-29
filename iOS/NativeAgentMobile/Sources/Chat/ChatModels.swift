import SwiftUI
import UIKit
import PhotosUI
import NativeAgentShared
import Synchronization
// Blueprint: | `ChatModels.swift` | Chat values, runtime controls and Mac transcript projection onto ChatMessage |

struct NotifiedChat: Equatable {
    let session: String
    var message: String?
    var destination: UUID?
}

struct ChatRuntimeControls: Equatable, Sendable, Codable {
    var model: String
    var reasoningEffort: String
    var serviceTier: String = "default"
    var fileAccess: String
    var providerId: String = ""
    var answerHeard: Bool? = nil
    var unsureWords: String? = nil
    var heardTo: HeardTo? = nil
    var isShare: Bool? = nil
    var retryQuestion: UUID? = nil

    static let defaults = ChatRuntimeControls(model: "", reasoningEffort: "high", serviceTier: "default", fileAccess: "auto")

    var normalized: ChatRuntimeControls {
        ChatRuntimeControls(
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            reasoningEffort: reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines),
            serviceTier: serviceTier.trimmingCharacters(in: .whitespacesAndNewlines),
            fileAccess: fileAccess.trimmingCharacters(in: .whitespacesAndNewlines),
            providerId: providerId.trimmingCharacters(in: .whitespacesAndNewlines),
            answerHeard: answerHeard,
            unsureWords: unsureWords,
            heardTo: heardTo,
            isShare: isShare, retryQuestion: retryQuestion
        )
    }

    func metadata(transport: String) throws -> [String: String] {
        let clean = normalized
        var out: [String: String] = [
            "clientSurface": "iphone",
            "source": "ios",
            "transport": transport,
            "sourceKey": try NativeAgentICloudBridgeConstants.mobileSourceKey,
            "routeKey": Self.deviceSourceKey
        ]
        if !clean.model.isEmpty { out["model"] = clean.model }
        if !clean.reasoningEffort.isEmpty { out["reasoningEffort"] = clean.reasoningEffort }
        if !clean.serviceTier.isEmpty { out["serviceTier"] = clean.serviceTier }
        out["fileAccess"] = clean.fileAccess
        if !clean.providerId.isEmpty { out["providerId"] = clean.providerId }
        if let retryQuestion { out["replacementUserMessageId"] = retryQuestion.uuidString }
        if clean.answerHeard == true { out["answerHeard"] = "true" }
        if let unsure = clean.unsureWords { out["unsureWords"] = unsure }
        try clean.heardTo?.send(in: &out)
        if clean.isShare == true { out[BridgeMessage.shareKey] = "true" }
        return out
    }

    private static let deviceSourceKeyCache = Mutex<String?>(nil)

    static func makeDeviceSourceKey(deviceName: String) -> String {
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iphone" : "iphone:\(name)"
    }

    @MainActor
    static func primeDeviceSourceKey() {
        let value = makeDeviceSourceKey(deviceName: UIDevice.current.name)
        deviceSourceKeyCache.withLock { $0 = value }
    }

    static var deviceSourceKey: String {
        deviceSourceKeyCache.withLock { $0 } ?? "iphone"
    }
}

struct ChatAttachmentSummary: Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var holder: String?
    var file: ConversationFile?
    var source: ConversationFile.Source { file.map { .captured($0) } ?? .current }
    var name: String
    var type: String
    var mime: String?
    var base64: String?
    var byteSize: Int?
    var utterance: SpeechUtterance?
    var wordsBefore: Int?
    var shape: ThingShape?
    var made: MadeVersion?

    init(_ attachment: MultimodalAttachment, fallbackName: String) {
        self.init(
            id: attachment.id,
            name: attachment.name ?? fallbackName,
            type: attachment.type,
            mime: attachment.mime,
            base64: attachment.base64,
            byteSize: attachment.byteSize,
            utterance: attachment.utterance
        )
        wordsBefore = attachment.wordsBefore
        shape = attachment.shape
        made = attachment.made
    }

    init(_ saved: PersistedAttachment) {
        self.init(
            id: saved.id,
            name: saved.name ?? "attachment",
            type: saved.type,
            mime: saved.mime,
            base64: saved.preview?.png?.base64EncodedString(),
            byteSize: saved.byteSize.map(Int.init),
            utterance: saved.utterance
        )
        wordsBefore = saved.wordsBefore
        shape = saved.shape
        made = saved.made
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        type: String,
        mime: String? = nil,
        base64: String? = nil,
        byteSize: Int? = nil,
        utterance: SpeechUtterance? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.mime = mime
        self.base64 = base64
        self.byteSize = byteSize
        self.utterance = utterance
    }
}

struct ChatMessage: Identifiable, Equatable, Sendable {
    enum Role: String { case user, assistant }
    let id: UUID
    let role: Role
    var text: String
    var isStreaming: Bool = false
    var kept: SpokenBoundary?
    var attachments: [ChatAttachmentSummary] = []
    var runId: String?
    var failureDetail: String?
    var matter: String?
    var completionState: String? = nil
    private(set) var terminalState: String?
    var at: Date? = nil
    var handed: String?
    var inHand: InHand?
    var pendingHand: InHand? { handed.map(InHand.handedFromPhone) ?? inHand }
    var savedID: String?
    var retryQuestion: UUID?
    private(set) var isWhole = false
    private(set) var readOn: HeardTo.Return?

    static func pending(id: UUID, run: String, text: String, handed: String?, held: InHand?,
                        attachments: [ChatAttachmentSummary], at: Date) -> ChatMessage {
        var message = ChatMessage(id: id, role: .user, text: text, attachments: attachments, runId: run)
        message.handed = handed
        message.inHand = held
        message.at = at
        return message
    }

    var isTerminalReply: Bool {
        role == .assistant && matter == nil && !isStreaming
            && (completionState == "completed" || completionState == "incomplete" || completionState == "failed")
    }

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        isStreaming: Bool = false,
        attachments: [ChatAttachmentSummary] = [],
        runId: String? = nil,
        failureDetail: String? = nil,
        matter: String? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.isStreaming = isStreaming
        self.attachments = attachments
        self.runId = runId
        self.failureDetail = failureDetail
        self.matter = matter
    }

    nonisolated static func projectChatRecords(_ records: [ChatMessageRecord]) throws -> [ChatMessage] {
        try records.compactMap { rec in
            let roleStr = rec.role
            let card = rec.interactionJSON != nil
            guard roleStr == "user" || roleStr == "assistant" || roleStr.isEmpty || card else { return nil }
            let role: ChatMessage.Role = roleStr == "user" ? .user : .assistant
            var message = ChatMessage(id: rec.mobileMessageID, role: role, text: card ? "" : rec.content,
                attachments: (rec.metadata?.attachments ?? []).map { ChatAttachmentSummary($0) }, runId: rec.runId,
                matter: try rec.cardMatter())
            if !roleStr.isEmpty { message.savedID = rec.id }
            message.isWhole = message.savedID != nil && message.matter == nil && rec.textExtent != .excerpt
                && rec.metadata?.partial != true && rec.metadata?.terminalState != "waiting"
            message.at = NativeTimestampFormat.parseISO8601FractionalFirst(rec.createdAt)
            if roleStr == "assistant" {
                message.retryQuestion = rec.retryQuestion.flatMap(UUID.init(uuidString:))
                let meta = rec.metadata
                message.readOn = meta?.readOn
                message.terminalState = meta?.terminalState
                message.failureDetail = meta?.error
                switch message.terminalState {
                case "failed": message.completionState = "failed"
                case "stopped": message.completionState = "incomplete"
                case "waiting", "interrupted":
                    message.completionState = "incomplete"
                    message.failureDetail = meta?.error ?? meta?.terminalState
                case "completed": message.completionState = "completed"
                default:
                    message.completionState = meta?.failureWork != nil || meta?.error != nil ? "failed"
                        : meta?.partial == true || meta?.cancelled == true ? "incomplete" : meta?.completionState
                }
            }
            return message
        }
    }
}

extension ChatMessageRecord {
    nonisolated var mobileMessageID: UUID { UUID(uuidString: id) ?? TranscriptMessageID.derived(id) }

    nonisolated func cardMatter() throws -> String? {
        try interactionJSON.map { "interaction:" + (try JSONDecoder().decode(CardIdentity.self, from: Data($0.utf8))).id }
    }

    nonisolated var askedMatter: String? { metadata?.approvalId }

    private struct CardIdentity: Decodable { let id: String }
}

struct ChatPhotoPreview {
    let thumbnail: UIImage
    var pickerItem: PhotosPickerItem? = nil
}

@MainActor
enum MobileChatSelectionIntent {
    private(set) static var explicitlySelectedSessionID: String?

    static func followMain() {
        explicitlySelectedSessionID = nil
    }

    static func selectSession(_ sessionID: String) {
        let clean = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        explicitlySelectedSessionID = clean.isEmpty ? nil : clean
    }
}
