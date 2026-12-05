import NativeAgentShared
import Observation
import SwiftUI
import UIKit

// Blueprint: | `MobileTranscriptView.swift` | The phone's conversation as one selectable document: the text view, its host handle and actions |

struct MobileTranscriptView: UIViewRepresentable {
    let input: MobileTranscriptInput
    let width: CGFloat
    let bottomInset: CGFloat
    let actions: MobileTranscriptActions
    let handle: MobileTranscriptHandle

    func makeCoordinator() -> MobileTranscriptController {
        MobileTranscriptController()
    }

    func makeUIView(context: Context) -> MobileTranscriptTextView {
        context.coordinator.textView
    }

    func updateUIView(_ view: MobileTranscriptTextView, context: Context) {
        context.coordinator.update(input, width: width, bottomInset: bottomInset, environment: context.environment, actions: actions,
                                   handle: handle)
    }

    static func dismantleUIView(_ view: MobileTranscriptTextView, coordinator: MobileTranscriptController) {
        coordinator.dismantle()
    }
}

struct MobileTranscriptBottomBar<Content: View>: UIViewControllerRepresentable {
    let transcript: MobileTranscriptHandle
    @ViewBuilder let content: Content

    func makeCoordinator() -> UIScrollEdgeElementContainerInteraction {
        let edge = UIScrollEdgeElementContainerInteraction()
        edge.edge = .bottom
        return edge
    }

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: AnyView(content.environment(\.self, context.environment)))
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.addInteraction(context.coordinator)
        return host
    }

    func updateUIViewController(_ host: UIHostingController<AnyView>, context: Context) {
        host.rootView = AnyView(content.environment(\.self, context.environment))
        transcript.bottomBarEdge = context.coordinator
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController host: UIHostingController<AnyView>, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}

@MainActor @Observable
final class MobileTranscriptHandle {
    var isAtEnd = true
    var isPreparing = true
    var issue: String?
    @ObservationIgnored weak var controller: MobileTranscriptController? {
        didSet { bottomBarEdge?.scrollView = controller?.textView }
    }
    @ObservationIgnored fileprivate weak var bottomBarEdge: UIScrollEdgeElementContainerInteraction? {
        didSet {
            if bottomBarEdge !== oldValue { bottomBarEdge?.scrollView = controller?.textView }
        }
    }

    init() {}

    /// Back to the end; the document follows from there. Before the document mounts there is nothing to move: it opens at its end.
    func goToLatest() {
        controller?.goToLatest()
    }
}

struct MobileTranscriptActions {
    var loadOlder: @MainActor () -> Void = {}
    var sendNow: @MainActor (UUID) -> Void = { _ in }
    var loadWholeMessage: @MainActor (UUID) -> Void = { _ in }
    var retrySend: @MainActor (UUID) -> Void = { _ in }
    var openExchange: @MainActor (OtherRoomExchange) -> Void = { _ in }
    var canRegenerate = false
    var regenerate: @MainActor (UUID, String) -> Void = { _, _ in }
    var canReadAloud = false
    var isReading = false
    var readAloud: @MainActor (String) -> Void = { _ in }
    var stopReading: @MainActor () -> Void = {}
}

/// The one text view. Nothing here or in the controller reads `.layoutManager`: that silently drops the view to TextKit 1.
final class MobileTranscriptTextView: UITextView {
    weak var controller: MobileTranscriptController?

    /// TextKit lays the viewport out here, and a scroll runs it too; hosted views follow their paragraphs after each pass.
    override func layoutSubviews() {
        super.layoutSubviews()
        controller?.didLayout()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        controller?.didDraw()
    }

    /// TextKit's estimate of the document's height changed: a reader following the end stays there.
    override var contentSize: CGSize {
        didSet {
            if contentSize.height != oldValue.height { controller?.documentResized() }
        }
    }

    /// Copy gives the selection's words as they read, line separators as newlines and no attachment characters.
    override func copy(_ sender: Any?) {
        guard let text = controller?.text(for: [selectedRange], markdown: false) else { return }
        UIPasteboard.general.string = text
    }

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        let before = contentOffset.y
        super.scrollRectToVisible(rect, animated: animated)
        if contentOffset.y != before || (animated && isScrollAnimating) { controller?.readerScrolled() }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let moved = super.accessibilityScroll(direction)
        if moved { controller?.readerScrolled() }
        return moved
    }
}
