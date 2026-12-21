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

final class MobileTranscriptTextView: UITextView {
    weak var controller: MobileTranscriptController?

    override func layoutSubviews() {
        super.layoutSubviews()
        controller?.didLayout()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        controller?.didDraw()
    }

    override var contentSize: CGSize {
        didSet {
            if contentSize.height != oldValue.height { controller?.documentResized() }
        }
    }

    override func copy(_ sender: Any?) {
        guard let controller, controller.hasPendingDocumentCommand else { copySelection(); return }
        controller.withWholeDocument { [weak self] in self?.copySelection() }
    }

    private func copySelection() {
        guard let text = controller?.text(for: [selectedRange], markdown: false) else { return }
        UIPasteboard.general.string = text
    }

    override func selectAll(_ sender: Any?) {
        guard let controller else { super.selectAll(sender); return }
        controller.withWholeDocument { [weak self] in self?.selectEverything() }
    }

    private func selectEverything() { super.selectAll(nil) }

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
