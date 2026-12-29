import AppKit
import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptDocumentView.swift` | `TranscriptDocumentView`: any run of a conversation as one document, telling the things it shows which conversation they belong to; hover bar, host handle, why the conversation could not be read over what is held of it, with Try again, the talk from above over it, what Escape lets go of once find is closed, and the notices, sheets and speech that end with the conversation they began in |

struct TranscriptDocumentView: View {
    var sessionID: String
    var presentation = "conversation"
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var floatingLift: CGFloat = 0
    var handle: TranscriptDocumentHandle?

    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    @State private var model = TranscriptDocumentModel()

    var body: some View {
        TranscriptDocumentRepresentable(
            sessionID: sessionID, presentation: presentation, topInset: topInset, bottomInset: bottomInset,
            floatingLift: floatingLift, pageVisible: chatStage.shown, pageLeft: chatStage.left, handle: handle, model: model,
            appModel: appModel, sent: appModel.chatSent[sessionID] ?? []
        )
        .modifier(TranscriptSeenFromAbove(above: handle?.above, topInset: topInset, bottomInset: bottomInset))
        .environment(\.transcriptSession, sessionID)
        .background { TranscriptEscape(sessionID: sessionID, find: handle?.find, above: handle?.above) }
        .overlay(alignment: .topLeading) { TranscriptHoverLayer(model: model) }
        .overlay(alignment: .bottom) {
            TranscriptToastLayer(model: model, bottomInset: bottomInset, floatingLift: floatingLift)
        }
        .overlay(alignment: .top) {
            notices.padding(.top, handle?.find.isOpen == true ? TranscriptFindStrip.room : 0)
        }
        .workDetail($model.activityTarget)
        .pageSheet(item: $model.dataMessage) { MessageJSONSheet(message: $0) }
        .pageSheet(item: $model.revising) { revision in
            TranscriptReviseSheet(revision: revision) { text in
                guard let controller = model.controller else { throw WireFailure(code: "face_unavailable", message: "The transcript closed.",
                    cause: nil, effects: .none) }
                try await controller.sendRevision(revision, text: text)
            }
        }
        .confirmationDialog("Retry this reply?", isPresented: Binding(
            get: { model.retryRequested && chatStage.shown }, set: { if !chatStage.folded { model.retryRequested = $0 } }
        ), titleVisibility: .visible) {
            Button("Continue from results") { retry(.continueFromResults) }
            Button("Restart turn") { retry(.restartConfirmed) }
            Button("Cancel", role: .cancel) { model.retryRequested = false }
        } message: {
            Text("Restarting can repeat this turn’s effects. Continue uses its recorded results.")
        }
    }

    @ViewBuilder private var notices: some View {
        if let issue = model.conversationIssue {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.md) {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    Text(ChatShellCopy.unreadableTitle).font(ShellType.labelSemibold).foregroundStyle(ShellInk.text)
                    Text(issue).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
                }
                Button("Try again") { model.controller?.held?.askAgain() }.buttonStyle(.shellPlain).font(ShellType.label)
            }
            .padding(NativeAgentShellLayout.plateInsets)
            .chatNotice()
            .padding(.horizontal, NativeAgentSpacing.md)
            .padding(.top, NativeAgentSpacing.md)
        } else if let issue = model.pressIssue {
            Text(issue).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
                .padding(NativeAgentShellLayout.plateInsets)
                .chatNotice()
                .padding(.horizontal, NativeAgentSpacing.md)
                .padding(.top, NativeAgentSpacing.md)
        } else if model.waitingForScript {
            ChatWaitingLine(text: "Waiting on the transcript… Close this conversation to stop viewing it.")
        } else if model.history.waiting {
            ChatWaitingLine(text: "Reading earlier messages… Close this conversation to cancel.")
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
    let find = TranscriptFind()
    let above = TranscriptFromAbove()
    @ObservationIgnored weak var controller: TranscriptDocumentController? {
        didSet { (find.controller, above.controller) = (controller, controller) }
    }
    @ObservationIgnored var pendingReveal: TranscriptReveal?
    @ObservationIgnored var places: [String: TranscriptPlace] = [:]

    init() {}

    func afterSend(in session: String) -> @MainActor () -> Void {
        { [weak self] in
            guard let reader = self?.controller, reader.sessionID == session else { return }
            reader.cancelSelection()
            reader.goToLatest()
        }
    }

    func goToLatest() { controller?.goToLatest() }
    func goTo(_ held: InHand) { controller?.goTo(held) }

    func standAtNewest(in session: String, on message: String? = nil) {
        places[session] = nil
        if let controller, controller.sessionID == session { controller.standAtNewest(on: message) }
    }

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
    var waitingForScript = true
    let history = TranscriptHistory()
    var hover: TranscriptHover?
    var codeCopy: TranscriptCodeCopy?
    var openWords: TranscriptOpenHint?
    let toasts = ChatToastQueue(displayDuration: 2.5, aloud: true)
    var activityTarget: WorkDetailTarget?
    var dataMessage: TranscriptMessageReference?
    var revising: TranscriptRevision?
    var retryRequested = false
    @ObservationIgnored var retryMessage: String?
    @ObservationIgnored var barHovered = false
    var speechOperation: UUID?
    var speechStarting: String?
    var ridingHeight: CGFloat = 0
    @ObservationIgnored weak var controller: TranscriptDocumentController?

    func take(_ session: String) {
        toasts.take(session)
        activityTarget = nil
        dataMessage = nil
        revising = nil
        retryRequested = false
        retryMessage = nil
        speechOperation = nil
        speechStarting = nil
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

struct TranscriptOpenHint: Equatable {
    var says: String
    var waits: Bool
    var anchor: CGPoint
}

private struct TranscriptHoverLayer: View {
    let model: TranscriptDocumentModel

    var body: some View {
        GeometryReader { _ in
            layers
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder private var layers: some View {
        if let hover = model.hover {
            HStack(spacing: NativeAgentSpacing.sm) {
                BubbleHoverBar(
                    message: hover.message,
                    canRetry: hover.canRetry,
                    onAsk: model.controller?.hand == nil ? nil : { askAbout(hover.message.id) },
                    onCopy: { model.controller?.copyMessage(hover.message.id) },
                    onRegenerate: { model.controller?.regenerate(hover.message.id) },
                    isReading: model.controller?.isReading(hover.message) == true,
                    onReadAloud: { model.controller?.readAloud(hover.message.id) },
                    onStopReading: { model.controller?.stopReading(hover.message.id) }
                )
                .environment(\.layoutDirection, TranscriptDirection.layout)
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
        if let open = model.openWords {
            HStack(spacing: NativeAgentShellLayout.dotGap) {
                if open.waits { NeedsYouDot() }
                Text(open.says).font(ShellType.label).foregroundStyle(ShellInk.quiet).lineLimit(1)
            }
            .padding(.horizontal, NativeAgentSpacing.sm)
            .padding(.vertical, NativeAgentSpacing.xs)
            .houseSurface(in: RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
            .fixedSize()
            .frame(width: 0, height: 0, alignment: .topLeading)
            .offset(x: open.anchor.x, y: open.anchor.y)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(NativeAgentMotion.fade)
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
            .transition(NativeAgentMotion.fade)
        }
    }

    private func askAbout(_ message: String) {
        guard let controller = model.controller else { return }
        controller.askAbout(controller.message(message))
    }
}

private struct TranscriptEscape: View {
    let sessionID: String
    let find: TranscriptFind?
    let above: TranscriptFromAbove?
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    @Environment(\.pageSheetStage) private var sheets

    var body: some View {
        if chatStage.shown, sheets?.top == nil {
            ZStack {
                if let find, find.isOpen { FaceEscape(holder: find) { hears(in: $0) || find.hasKeys } }
                if let above, above.isOpen { FaceEscape(holder: above) { hears(in: $0) || above.hasKeys } }
                if let hand = appModel.hand(in: sessionID), hand.thing != nil { FaceEscape(holder: hand) { hears(in: $0) } }
            }
            .accessibilityHidden(true)
        }
    }

    private func hears(in window: NSWindow) -> Bool {
        guard let text = window.firstResponder as? NSTextView, text.isEditable else { return true }
        return ComposerEditor.standing(in: window, for: sessionID)?.isTypedIn == true
    }
}

private struct TranscriptToastLayer: View {
    let model: TranscriptDocumentModel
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
                .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .bottom))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion), value: toast)
    }

    private var floating: CGFloat {
        model.ridingHeight > 0 ? floatingLift + model.ridingHeight : 0
    }
}

private struct TranscriptDocumentRepresentable: NSViewRepresentable {
    let sessionID: String
    let presentation: String
    let topInset: CGFloat
    let bottomInset: CGFloat
    let floatingLift: CGFloat
    let pageVisible: Bool
    let pageLeft: Bool
    let handle: TranscriptDocumentHandle?
    let model: TranscriptDocumentModel
    let appModel: AppModel
    let sent: [SentMessage]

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
        context.coordinator.together {
            context.coordinator.update(
                sessionID: sessionID, presentation: presentation, topInset: topInset, bottomInset: bottomInset,
                floatingLift: floatingLift, pageVisible: pageVisible, pageLeft: pageLeft, environment: context.environment, appModel: appModel,
                handle: handle, sent: sent
            )
        }
    }

    static func dismantleNSView(_ view: TranscriptDocumentScrollView, coordinator: TranscriptDocumentController) {
        coordinator.dismantle()
    }
}

struct TranscriptReveal: Equatable {
    var session: String
    var message: String
    var passage: String?
    var spot: TranscriptFindSpot? = nil
    var held: InHand? = nil
    var depth: CGFloat? = nil
    var readAnswer = false
    var answerTurn: String? = nil
}

struct TranscriptPlace: Equatable, Codable {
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
                    .disabled(sending)
                HStack {
                    if let failure { Text(failure).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
                    Spacer()
                    Button("Send revision") {
                        sending = true; failure = nil
                        let close = dismiss, submitted = text
                        Task {
                            defer { sending = false }
                            do {
                                try await send(submitted)
                                if text == submitted { close() }
                            } catch { failure = error.localizedDescription }
                        }
                    }
                        .buttonStyle(.nativeAgentMain)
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
}
