import AppKit
import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptAttachments.swift` | The Mac's hosted attachment views on the Shared hosts: conversation data, box, host and model, and a sent message's chips until the conversation carries them |

@MainActor final class TranscriptAttachments: TranscriptAttachmentHosts<TranscriptAttachmentBox, TranscriptAttachmentRoot> {
    var openExchange: (OtherRoomExchange) -> Void = { _ in }
    var retryMessage: (String) -> Void = { _ in }

    private struct HostTraits: Equatable {
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?
        let quietCaptureSession: ObjectIdentifier?
        let quietOffscreenRead: Bool
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let controlActiveState: ControlActiveState
        let isEnabled: Bool
        let hud: Bool
        let sheetRoom: CGSize?

        init(_ environment: EnvironmentValues) {
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
            quietCaptureSession = environment.quietCaptureSession.map(ObjectIdentifier.init)
            quietOffscreenRead = environment.quietOffscreenRead
            reduceMotion = environment.accessibilityReduceMotion
            reduceTransparency = environment.accessibilityReduceTransparency
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            controlActiveState = environment.controlActiveState
            isEnabled = environment.isEnabled
            hud = environment.hudInk
            sheetRoom = environment.sheetRoom
        }
    }

    private var data: TranscriptAttachmentData?
    private var environment: EnvironmentValues?
    private var hostTraits: HostTraits?

    func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        retained(blockID: blockID, ref: ref, role: role, rebind: { box in
            box.model = data.map { TranscriptAttachmentModel(ref, blockID: blockID, role: role, in: $0) }
                ?? .waiting("Waiting on attachment data… Close this conversation to stop viewing it.")
        }) { resized in
            let model = data.map { TranscriptAttachmentModel(ref, blockID: blockID, role: role, in: $0) }
                ?? .waiting("Waiting on attachment data… Close this conversation to stop viewing it.")
            let box = TranscriptAttachmentBox(model: model, environment: environment)
            box.resized = resized
            box.open = { [weak self] exchange in self?.openExchange(exchange) }
            box.retry = { [weak self] message in self?.retryMessage(message) }
            let host = NSHostingController(rootView: TranscriptAttachmentRoot(box: box))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.view.clipsToBounds = true
            return (box, host)
        }
    }

    func updateEnvironment(_ environment: EnvironmentValues) {
        let nextTraits = HostTraits(environment)
        self.environment = environment
        guard hostTraits != nextTraits else { return }
        hostTraits = nextTraits
        refresh(columnWidth: columnWidth) { entry, _ in
            entry.box.environment = environment
            return true
        }
    }

    func update(_ data: TranscriptAttachmentData, environment: EnvironmentValues, columnWidth: CGFloat) {
        self.data = data
        self.environment = environment
        if hostTraits == nil { hostTraits = HostTraits(environment) }
        refresh(columnWidth: columnWidth) { entry, blockID in
            let hadEnvironment = entry.box.environment != nil
            if !hadEnvironment { entry.box.environment = environment }
            if entry.box.model.matchesSelfContained(entry.ref) { return !hadEnvironment }
            let model = TranscriptAttachmentModel(entry.ref, blockID: blockID, role: entry.role, in: data)
            guard model != entry.box.model else { return !hadEnvironment }
            entry.box.model = model
            return true
        }
    }
}

struct TranscriptAttachmentData: Equatable {
    var sessionID: String
    var state: FaceReadState?
    var actions: [MessageActionFace]
    var attachments: [FaceResolvedAttachment]
    var visibleReply: VisibleReplyTarget?
    var sent: [String: FaceAttachment] = [:]

    init(sessionID: String, conversation: ConversationFace?) {
        self.sessionID = sessionID
        state = conversation?.state
        actions = conversation.map(\.actions) ?? []
        attachments = conversation.map(\.attachments) ?? []
        visibleReply = conversation?.visibleReply
    }
}

@MainActor @Observable
final class TranscriptAttachmentBox {
    var model: TranscriptAttachmentModel
    var environment: EnvironmentValues?
    @ObservationIgnored var resized: () -> Void = {}
    @ObservationIgnored var open: (OtherRoomExchange) -> Void = { _ in }
    @ObservationIgnored var retry: (String) -> Void = { _ in }

    init(model: TranscriptAttachmentModel, environment: EnvironmentValues?) {
        self.model = model
        self.environment = environment
    }
}

enum TranscriptAttachmentModel: Equatable {
    case resolved(FaceResolvedAttachment, ref: TranscriptAttachmentRef, role: String, retries: Bool)
    case table(ChatMarkdownTable, cells: [[AttributedString]])
    case otherRoom(OtherRoomExchange)
    case sent(FaceAttachment)
    case waiting(String)
    case unavailable(String)

    init(_ ref: TranscriptAttachmentRef, blockID: String, role: String, in data: TranscriptAttachmentData) {
        switch ref {
        case .table(let table):
            let cells = ([table.header] + table.rows).map { row in
                (0..<table.columnCount).map { ChatRichContentParser.inline(table.cell(row, $0)).presentation }
            }
            self = .table(table, cells: cells)
        case .otherRoom(let exchange): self = .otherRoom(exchange)
        default:
            if let sent = data.sent[blockID], !data.attachments.contains(where: { $0.id == blockID }) {
                self = .sent(sent)
                return
            }
            guard let state = data.state else {
                self = .waiting("Waiting on conversation attachments… Close this conversation to stop viewing it.")
                return
            }
            if case .unavailable(let failure) = state {
                self = .unavailable(failure.localizedDescription)
                return
            }
            if let attachment = data.attachments.first(where: { $0.id == blockID }) {
                self = .resolved(attachment, ref: ref, role: role,
                                 retries: data.actions.contains { $0.message == attachment.message && $0.canRetry })
                return
            }
            switch state {
            case .waiting(let owner): self = .waiting("Waiting on \(owner)… Close this conversation to stop viewing it.")
            case .unavailable(let failure): self = .unavailable(failure.localizedDescription)
            case .ready:
                self = .waiting("Waiting on attachment \(blockID)'s resolved presentation. Its absence does not settle it.")
            }
        }
    }

    func matchesSelfContained(_ ref: TranscriptAttachmentRef) -> Bool {
        switch (self, ref) {
        case (.table(let current, _), .table(let next)): current == next
        default: false
        }
    }
}
