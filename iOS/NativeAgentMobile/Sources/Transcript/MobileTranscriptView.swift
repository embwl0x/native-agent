import NativeAgentShared
import Observation
import SwiftUI
import UIKit

// Blueprint: | `MobileTranscriptView.swift` | The phone's conversation as one selectable document: the text view, drawn half a screen above what shows, its host handle and actions, the Inbox rows its cards show, and the bar below it, given what it draws once |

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
        context.coordinator.together {
            context.coordinator.update(input, width: width, bottomInset: bottomInset, environment: context.environment, actions: actions,
                                       handle: handle)
        }
    }

    static func dismantleUIView(_ view: MobileTranscriptTextView, coordinator: MobileTranscriptController) {
        coordinator.dismantle()
    }
}

struct MobileTranscriptBottomBar<Content: View>: UIViewControllerRepresentable {
    let transcript: MobileTranscriptHandle
    let content: Content

    @MainActor final class Coordinator {
        let edge = UIScrollEdgeElementContainerInteraction()
        let environment = HostedEnvironment()

        init() { edge.edge = .bottom }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIHostingController<Hosted<Content>> {
        context.coordinator.environment.follow(context.environment)
        let host = UIHostingController(rootView: Hosted(environment: context.coordinator.environment, content: content))
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.addInteraction(context.coordinator.edge)
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Hosted<Content>>, context: Context) {
        context.coordinator.environment.follow(context.environment)
        transcript.bottomBarEdge = context.coordinator.edge
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController host: UIHostingController<Hosted<Content>>, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}

@MainActor @Observable
final class MobileTranscriptHandle {
    @ObservationIgnored var shownOperation: (session: String, act: MessageViewpoint.Operation)?
    var isAtEnd = true

    var viewpoint: MessageViewpoint? {
        guard uncovered, let reader = controller, reader.isPainted, let session = reader.sessionKey,
              session == ChatStore.shared.shownConversation else { return nil }
        let open = shownOperation?.session == session ? shownOperation?.act : nil
        return reader.viewpoint(in: session, operation: open) { id in
            guard let row = reader.messages[id], row.role == .assistant, row.isWhole else { return nil }
            return row.savedID.map { ($0, row.text) }
        }
    }
    var sharedWords: String?
    var uncovered: Bool { sharedWords == nil && PhoneRoom.shared.covering == nil && !PhoneRoom.shared.isDrawerOpen }
    var roomHeight: CGFloat = 0
    var endsAtFoot = false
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

    @ObservationIgnored let tableLooks = TableLooks()
    @ObservationIgnored var sought: (session: String, message: String, destination: UUID?, held: InHand?)?
    @ObservationIgnored var owesStanding = false
    @ObservationIgnored private var opened: (session: String, read: TranscriptLastRead?)?
    @ObservationIgnored private var shared: ReplyReading?
    @ObservationIgnored private var heldRoom: ConversationRoom?
    private(set) var missing: TranscriptSince?
    @ObservationIgnored private var stood: (session: String, since: TranscriptSince?)?
    @ObservationIgnored private var staysPut = false
    @ObservationIgnored private var drawn: (session: String, today: PartFaceSnapshot?, lines: [AgentDoing])?
    @ObservationIgnored private var carded: (inbox: PartFaceSnapshot?, matters: Set<String>, shown: MobileTranscriptInbox)?
    private var returns = 0

    func since(in session: String) -> TranscriptSince? {
        _ = returns
        guard !session.isEmpty, PhoneHand.shared.hold != nil else { return nil }
        let shelf = ConversationShelf.shared, remote = PhoneHand.shared.now?.readings?[session]
        let room = shelf.page(in: session)
        let returning = opened?.session != session
        if returning {
            opened = (session, shelf.lastRead(in: session).map(TranscriptLastRead.init(note:)))
        }
        guard let opened else { return nil }
        if !returning, stood?.session == session, shared == remote, heldRoom == room { return stood?.since }
        shared = remote
        _ = PhoneHand.shared.standing
        let whole = PhoneHand.shared.isWhole
        heldRoom = whole ? room : nil
        let place = shelf.readingPlace(in: session, after: opened.read, shared: remote, whole: whole)
        let position = place.through?.message ?? place.first
        let resumes = returning ? !staysPut && sought == nil : owesStanding
        let anchor = position.flatMap { id in resumes || room.messages.contains { $0.id.uuidString == id } ? id : nil }
        let since = anchor.map { TranscriptSince(message: $0, at: place.through?.at,
                                                  first: place.first, visit: opened.read?.at) }
        if returning { owesStanding = resumes && (!whole || since?.first != nil || room.hasOlder || room.messages.isEmpty) }
        stood = (session, since)
        staysPut = false
        return since
    }

    func isStanding(at since: TranscriptSince?, in session: String) -> Bool {
        guard let stood, stood.session == session else { return false }
        return stood.since == since
    }

    func stands(_ stands: TranscriptStands) {
        let next: TranscriptSince? = if case .missing(let since) = stands, since == stood?.since { since } else { nil }
        if missing != next { missing = next }
    }

    func findMissing() async {
        let shelf = ConversationShelf.shared
        guard owesStanding, sought == nil, let missing, let session = stood?.session, stood?.since == missing, PhoneHand.shared.standing == .here else { return }
        guard let held = PhoneHand.shared.hold else { return }
        let located: Bool
        do { located = try await shelf.show(backTo: missing.message, in: session) }
        catch {
            NSLog("[MobileTranscript] I couldn't look for a missing place: %@", error.localizedDescription)
            return
        }
        guard !located, PhoneHand.shared.isCurrent(held), PhoneHand.shared.isWhole, owesStanding, sought == nil else { return }
        shelf.stopLooking(for: missing.message, in: session)
        guard !shelf.window(session).contains(where: { $0.id.uuidString == missing.message }) else { return }
        let room = shelf.page(in: session)
        guard !Task.isCancelled, room.readError == nil, let stood, stood.session == session, stood.since == missing else { return }
        do { try await shelf.forgetRead(in: session) }
        catch {
            NSLog("[MobileTranscript] I couldn't let go of a missing place: %@", error.localizedDescription)
            return
        }
        guard PhoneHand.shared.isCurrent(held), self.stood?.session == session, self.stood?.since == missing else { return }
        opened = (session, nil)
        self.stood = (session, nil)
        owesStanding = false
        returns += 1
    }

    func doings(_ today: PartFaceSnapshot?, in session: String) -> [AgentDoing] {
        if let drawn, drawn.session == session, drawn.today == today { return drawn.lines }
        let lines = AgentDoing.lines(today?.drawnFace).map { doing in
            guard let open = doing.open, !PhoneReach.opens(open) || open == "chat:" + session else { return doing }
            return AgentDoing(id: doing.id, title: doing.title, at: doing.at, open: nil)
        }
        drawn = (session, today, lines)
        return lines
    }

    func inbox(_ inbox: PartFaceSnapshot?, for matters: Set<String>) -> MobileTranscriptInbox {
        if let carded, carded.matters == matters, carded.inbox == inbox { return carded.shown }
        let shown = MobileTranscriptInbox(inbox?.drawnFace, for: matters)
        carded = (inbox, matters, shown)
        return shown
    }

    func cameBack() {
        staysPut = !isAtEnd
        opened = nil
        stood = nil
        returns += 1
    }

    func endSeek() {
        controller?.cancelDestination()
        if owesStanding, let missing, let session = stood?.session {
            ConversationShelf.shared.stopLooking(for: missing.message, in: session)
        }
        if let sought {
            if let id = sought.destination { PhoneDestinations.shared.arrived(id) }
            ConversationShelf.shared.stopLooking(for: sought.message, in: sought.session)
        }
        sought = nil
    }

    func goToLatest() {
        endSeek()
        owesStanding = false
        ConversationShelf.shared.latest()
        controller?.goToLatest()
    }

    func go(to message: String, in session: String, destination: UUID? = nil, held: InHand? = nil) {
        guard let target = UUID(uuidString: message) else { return }
        endSeek()
        sought = (session, message, destination, held)
        owesStanding = false
        controller?.goToSought()
        Task {
            let store = ChatStore.shared
            await store.restorationTask?.value
            guard sought?.message == message, sought?.session == session, store.selectedSessionID == session else { return }
            let found = await store.loadHistory(backTo: target, in: session)
            guard let sought, sought.session == session, sought.message == message,
                  sought.destination == destination, found != true else { return }
            if destination != nil {
                SystemToastCenter.shared.push(info: "I don’t have that answer here yet. I’ll show it when it arrives.")
            } else {
                endSeek()
                if found == false { store.errorBanner = "I can’t find that message in this conversation." }
                else if store.shownReadError == nil { SystemToastCenter.shared.push(info: "I don’t have that message here yet.") }
            }
        }
    }
}

struct MobileTranscriptActions {
    var conversation = ""
    var extend: @MainActor (String, Bool) -> Void = { _, _ in }
    var sendNow: @MainActor (UUID) -> Void = { _ in }
    var retrySend: @MainActor (UUID) -> Void = { _ in }
    var openPlace: @MainActor (String) -> Void = { _ in }
    var openThing: @MainActor (PhoneThing, UIView?) -> Void = { _, _ in }
    var canRegenerate = false
    var regenerate: @MainActor (UUID, String) -> Void = { _, _ in }
    var canReadAloud = false
    var isReading = false
    var canContinue: @MainActor (ChatMessage) -> Bool = { _ in false }
    var readAloud: @MainActor (ChatMessage, Bool) -> Bool = { _, _ in false }
    var stopReading: @MainActor () -> Void = {}
}

final class MobileTranscriptTextView: UITextView {
    weak var controller: MobileTranscriptController?
    var drawnAbove: CGFloat { bounds.height / 2 }

    @available(iOS 27.0, *)
    override func viewportBounds(for textViewportLayoutController: NSTextViewportLayoutController) -> CGRect {
        var seen = super.viewportBounds(for: textViewportLayoutController)
        seen.origin.y -= drawnAbove
        seen.size.height += drawnAbove
        return seen
    }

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
        controller?.rowWindow.copy = nil
        guard let controller, controller.rowWindow.selection != nil else { copySelection(); return }
        controller.rowWindow.copy = { [weak self] in self?.copySelection() }
    }

    private func copySelection() {
        guard let text = controller?.text(for: [selectedRange], markdown: false) else { return }
        UIPasteboard.general.string = text
    }

    override func selectAll(_ sender: Any?) {
        guard let controller else { super.selectAll(sender); return }
        controller.readerTookOver()
        controller.rowWindow.cancelSelection()
        if controller.documentComplete { return selectEverything() }
        controller.rowWindow.selection = { [weak self] in self?.selectEverything() }
        controller.withWholeDocument()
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
