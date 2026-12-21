import AppKit
import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptDocumentView.swift` | `TranscriptDocumentView`: any run of a conversation as one document, telling the things it shows which conversation they belong to; hover bar, sheets, host handle |

struct TranscriptDocumentView: View {
    var sessionID: String
    var presentation = "conversation"
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var floatingLift: CGFloat = 0
    var handle: TranscriptDocumentHandle?

    @Environment(AppModel.self) private var appModel
    @Environment(\.sheetRoom) private var room
    @Environment(\.chatStage) private var chatStage
    @State private var model = TranscriptDocumentModel()

    var body: some View {
        TranscriptDocumentRepresentable(
            sessionID: sessionID, presentation: presentation, topInset: topInset, bottomInset: bottomInset,
            floatingLift: floatingLift, pageVisible: chatStage.shown, handle: handle, model: model, appModel: appModel, sent: appModel.chatSent[sessionID] ?? []
        )
        .environment(\.transcriptSession, sessionID)
        .overlay(alignment: .topLeading) { TranscriptHoverLayer(model: model) }
        .overlay(alignment: .bottom) {
            TranscriptToastLayer(model: model, handle: handle, bottomInset: bottomInset, floatingLift: floatingLift)
        }
        .overlay(alignment: .top) {
            if let issue = model.conversationIssue ?? model.commandIssue ?? model.pressIssue {
                Text(issue).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
                    .padding(NativeAgentShellLayout.plateInsets)
                    .chatNotice()
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .padding(.top, NativeAgentSpacing.md)
            } else if model.waitingForScript {
                ChatWaitingLine(text: "Waiting on the transcript… Close this conversation to stop viewing it.")
            } else if model.waitingForCompleteDocument {
                ChatWaitingLine(text: "Reading earlier messages… Close this conversation to cancel.")
            }
        }
        .pageSheet(item: $model.dataMessage) { MessageJSONSheet(message: $0) }
        .pageSheet(item: $model.revising) { revision in
            TranscriptReviseSheet(revision: revision) { text in
                guard let controller = model.controller else { throw WireFailure(code: "face_unavailable", message: "The transcript closed.",
                    cause: nil, effects: .none) }
                try await controller.sendRevision(revision, text: text)
            }
        }
        .sheet(isPresented: Binding(get: { model.openedContact != nil }, set: { if !$0 { model.openedContact = nil } })) {
            if let contact = model.openedContact {
                SimpleContactThread(contactID: contact) { model.openedContact = nil }
                    .frame(minWidth: min(600, room?.width ?? 600), minHeight: min(500, room?.height ?? 500))
                    .closable { model.openedContact = nil }
                    .environment(\.pageSheetStage, nil)
            }
        }
        .confirmationDialog("Retry this reply?", isPresented: Binding(
            get: { model.retryRequested }, set: { model.retryRequested = $0 }
        ), titleVisibility: .visible) {
            Button("Continue from results") { retry(.continueFromResults) }
            Button("Restart turn") { retry(.restartConfirmed) }
            Button("Cancel", role: .cancel) { model.retryRequested = false }
        } message: {
            Text("Restarting can repeat this turn’s effects. Continue uses its recorded results.")
        }
    }

    private func retry(_ choice: RetryChoice) {
        guard let message = model.retryMessage else { return }
        model.controller?.retry(message, choice: choice)
        model.retryRequested = false
    }

}

@MainActor @Observable
final class TranscriptDocumentHandle {
    var isAtEnd = true
    var turnLineRides = false
    var latestShown = false
    @ObservationIgnored weak var controller: TranscriptDocumentController?
    @ObservationIgnored var pendingReveal: TranscriptReveal?
    @ObservationIgnored var places: [String: TranscriptPlace] = [:]

    init() {}

    func showFind() { controller?.find(.showFindInterface) }
    func findNext() { controller?.find(.nextMatch) }
    func findPrevious() { controller?.find(.previousMatch) }
    func goToLatest() { controller?.goToLatest() }

    func reveal(_ asked: TranscriptReveal) {
        pendingReveal = asked
        Task { @MainActor [weak self] in
            guard let self, let asked = pendingReveal, let controller, controller.sessionID == asked.session else { return }
            pendingReveal = nil
            controller.reveal(asked)
        }
    }
}

@MainActor @Observable
final class TranscriptDocumentModel {
    var conversationIssue: String?
    var pressIssue: String?
    var commandIssue: String?
    @ObservationIgnored var commandOperation: String?
    var waitingForScript = true
    var waitingForCompleteDocument = false
    var hover: TranscriptHover?
    var codeCopy: TranscriptCodeCopy?
    let toasts = ChatToastQueue(displayDuration: 2.5)
    var dataMessage: TranscriptMessageReference?
    var revising: TranscriptRevision?
    var openedContact: String?
    var retryRequested = false
    @ObservationIgnored var retryMessage: String?
    @ObservationIgnored var barHovered = false
    var speechOperation: UUID?
    var ridingHeight: CGFloat = 0
    @ObservationIgnored weak var controller: TranscriptDocumentController?

    func show(_ text: String) {
        toasts.show(text)
    }
}

struct TranscriptHover: Equatable {
    var message: TranscriptMessageReference
    var canRetry: Bool
    var seatsRight: Bool
    var anchor: CGPoint
}

struct TranscriptCodeCopy: Equatable {
    var blockID: String
    var anchor: CGPoint
}

private struct TranscriptHoverLayer: View {
    let model: TranscriptDocumentModel

    var body: some View {
        GeometryReader { _ in
            layers
        }
    }

    @ViewBuilder private var layers: some View {
        if let hover = model.hover {
            HStack(spacing: NativeAgentSpacing.sm) {
                BubbleHoverBar(
                    message: hover.message,
                    canRetry: hover.canRetry,
                    onCopy: { model.controller?.copyMessage(hover.message.id) },
                    onRegenerate: { model.controller?.regenerate(hover.message.id) },
                    isReading: model.controller?.isReading(hover.message) == true,
                    onReadAloud: { model.controller?.readAloud(hover.message.id) },
                    onStopReading: { model.controller?.stopReading() }
                )
                .onHover { hovering in
                    model.barHovered = hovering
                    if !hovering { model.controller?.rehover() }
                }
            }
            .fixedSize()
            .frame(width: 0, height: 0, alignment: hover.seatsRight ? .topTrailing : .topLeading)
            .offset(x: hover.anchor.x, y: hover.anchor.y)
            .transition(.opacity)
        }
        if let code = model.codeCopy {
            Button {
                model.controller?.copyCode(code.blockID)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(ShellType.glyph)
            }
            .buttonStyle(.shellGlyph)
            .help("Copy code")
            .accessibilityLabel("Copy code block")
            .fixedSize()
            .frame(width: 0, height: 0, alignment: .trailing)
            .offset(x: code.anchor.x, y: code.anchor.y)
        }
    }


}

private struct TranscriptToastLayer: View {
    let model: TranscriptDocumentModel
    let handle: TranscriptDocumentHandle?
    let bottomInset: CGFloat
    let floatingLift: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toast = model.toasts.current
        ZStack {
            if let toast {
                HouseGlassContainer(spacing: 0) {
                    NoticePill(text: toast)
                }
                .padding(.bottom, bottomInset + NativeAgentSpacing.sm + floating)
                .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottom))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion), value: toast)
    }

    private var floating: CGFloat {
        if model.ridingHeight > 0 { return floatingLift + model.ridingHeight }
        guard handle?.latestShown == true else { return 0 }
        return max(0, NativeAgentSpacing.lg - bottomInset) + floatingLift + NativeAgentShellLayout.controlHeight + NativeAgentSpacing.sm
    }
}

private struct TranscriptDocumentRepresentable: NSViewRepresentable {
    let sessionID: String
    let presentation: String
    let topInset: CGFloat
    let bottomInset: CGFloat
    let floatingLift: CGFloat
    let pageVisible: Bool
    let handle: TranscriptDocumentHandle?
    let model: TranscriptDocumentModel
    let appModel: AppModel
    let sent: [SendRequest]

    func makeCoordinator() -> TranscriptDocumentController {
        TranscriptDocumentController(model: model)
    }

    func makeNSView(context: Context) -> TranscriptDocumentScrollView {
        context.coordinator.scrollView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: TranscriptDocumentScrollView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: TranscriptDocumentScrollView, context: Context) {
        context.coordinator.update(
            sessionID: sessionID, presentation: presentation, topInset: topInset, bottomInset: bottomInset,
            floatingLift: floatingLift, pageVisible: pageVisible, environment: context.environment, appModel: appModel, handle: handle, sent: sent
        )
    }

    static func dismantleNSView(_ view: TranscriptDocumentScrollView, coordinator: TranscriptDocumentController) {
        coordinator.dismantle()
    }
}

struct TranscriptReveal: Equatable {
    var session: String
    var message: String
    var passage: String?
}

struct TranscriptPlace: Equatable {
    var message: String
    var line: TranscriptReaderCore.Place
    var openingMessageID: String
}

struct TranscriptRevision: Identifiable, Equatable {
    var session: String
    var id: String
    var text: String
}

struct TranscriptReviseSheet: View {
    let revision: TranscriptRevision
    let send: (String) async throws -> Void
    @SheetDismiss private var dismiss
    @Environment(\.sheetInPlace) private var place
    @State private var text = ""
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        PageSheetHost(title: "Revise", size: .reading, onDone: { dismiss() }) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                Text("Change these words the way you'd have them. Your version is sent as your message, and both versions are kept.")
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
                TextEditor(text: $text).transcriptFont().frame(minHeight: place == nil ? 220 : nil, idealHeight: place == nil ? nil : 220)
                HStack {
                    if let failure { Text(failure).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
                    Spacer()
                    Button("Send revision") {
                        sending = true; failure = nil
                        let close = dismiss
                        Task {
                            defer { sending = false }
                            do { try await send(text); close() } catch { failure = error.localizedDescription }
                        }
                    }
                        .buttonStyle(.shellProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || text.trimmingCharacters(in: .whitespacesAndNewlines) == revision.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }.padding(NativeAgentSpacing.lg)
        }
        .onAppear { text = revision.text }
    }
}

struct TranscriptMessageReference: Identifiable, Equatable {
    var session: String
    var id: String
    var role: String
    var action: MessageActionFace?
}
