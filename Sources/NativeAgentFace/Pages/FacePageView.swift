import AppKit
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `FacePageView.swift` | Page slots, answering doors and document demands, a leaf or view block handed to what draws it, a `made` leaf to the strip of what the agent made, its pieces and wall opening over the page (`MadePageRoom`); a page `FaceFence.keepsMain` does not keep (not Trust, the Inbox, a single item's sheet or the approvals list) drawn in the house look (`facePageKit`), its summary on its sections' heading edge and its scrolling rows dissolving under it, a fenced page as before; one body for a page's whole life (its heading above one `FaceSelectionView`, or the top of what scrolls in it where the page is given little space, `pageHeadScrolls`), waiting, reading, failed or drawn, what it last held (`HeldPicture`) drawn as that same face until its first reading, which then arrives as a difference in it, a link pressed before that answered as it arrives if a row still offers it, an item opened beside or over its list (`FaceBeside`), and a link that will not open said on the row touched; Memories' own search (`MemorySearch`) under its heading, what it found over the list and a memory opened in place (`MemoryReading`); the Desk's open item, the sections its face leads with up to its tools, drawn there with its own session, shown waiting the moment a row is clicked until that item is published or could not be, and gone the moment it is closed, the engine told one act after another; `FaceObservation` holds its body reader only while its page is shown or reached for (`facePageStage`), one reader told when the page comes into sight or folds away, and its view's own search slot only until that search is replaced or the view closes, and a page's waiting spinner is still while it is hidden; MacFaceLinks owns destinations, a Desk item's Reply being none of them: it is taken in hand where it was pressed (`AppModel+DeskReply`); what is pointed at on a page is held by the ask bar of the window it is in, else by the conversation |

struct FacePageView: View {
    static let standaloneInset = NativeAgentSpacing.pageInset
    let page: String
    var only: String? = nil
    var rowID: String? = nil
    var reading: SidebarItem? = nil
    var readsAlways = false
    var approvals = false
    var activity: ((ActivitySection) -> Void)? = nil
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.quietCaptureSession) private var capture
    @Environment(\.faceStyle) private var faceStyle
    @Environment(\.facePageStage) private var pageStage
    @Environment(\.pageHeadScrolls) private var headScrolls
    @State private var ownReadIssue: String?
    private var readIssue: String? { ownReadIssue }
    @State private var activityTarget: ActivityTarget?
    @State private var document: PageDocument?
    @State private var opening: String?
    @State private var closing: Set<String> = []
    @State private var deskActs: Task<Void, Never>?
    @State private var found = false
    @State private var memories = MemoryPage()
    @State private var early: (link: String, from: FacePageSession)?
    private var sessions: FacePageSessions {
        if let capture, capture.page == page, capture.pageFace != nil { return capture.pageSessions }
        return appModel.pageSessions
    }
    private var session: FacePageSession { sessions.page(page) }

    private struct ActivityTarget: Identifiable {
        let reference: WorkOverviewReference
        var id: String { reference.kind.rawValue + ":" + reference.id }
    }

    private struct PageDocument: Identifiable {
        let id: UUID
        let subject: DocumentSubject
    }

    private var snapshot: PartFaceSnapshot? { Self.snapshot(page, appModel: appModel, capture: capture) }

    @MainActor static func snapshot(_ page: String, appModel: AppModel, capture: QuietCaptureSession?) -> PartFaceSnapshot? {
        if capture?.page == page, let held = capture?.pageFace { return held }
        return appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)
    }
    private var held: PartFace? {
        guard snapshot == nil, capture == nil, pageIssue == nil, !isReading || readIssue == nil else { return nil }
        return appModel.picture.page(page)
    }
    private var title: String { QuietPages.page(named: page)?.title ?? page }
    private var isReading: Bool { readsAlways || reading.map { appModel.panelIsReading($0) } ?? false }
    private var housePage: Bool { !FaceFence.keepsMain(page: page, item: rowID, approvals: approvals) }
    private var showsIssueInPlace: Bool { rowID != nil || only != nil ? snapshot?.drawnFace == nil : snapshot == nil && isReading }

    private var pageIssue: String? {
        guard AppDoorNames.ownPageRefusal(page) == nil,
              let catalog = appModel.face.slot(PageFaceKey.catalog).value(as: PartFaceCatalog.self) else { return nil }
        if let failure = catalog.failure { return failure.message }
        if catalog.claims[page] == nil { return "None of my parts draws this page right now. Restore its part, or open another page." }
        return nil
    }

    var body: some View {
        content
            .environment(\.facePageKit, housePage)
            .environment(\.facePage, true)
            .environment(\.faceRowsPage, page)
            .environment(\.faceRowNotes, appModel.rowNotes)
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: [.top, .bottom])
            .authoredSecretEntry(page: page)
            .safeAreaInset(edge: .bottom) {
                if let readIssue, !showsIssueInPlace { FaceObservationIssue(text: readIssue) }
            }
            .modifier(FaceObservation(demand: .key(.page(page)), reported: $ownReadIssue)).environment(\.boardPage, page)
            .onAppear {
                FaceLinkLog.during = .mount(page: page)
                if capture == nil { appModel.picture.openedPage(page) }
            }
            .onDisappear { if capture == nil { appModel.picture.leftPage(page) } }
            .onChange(of: snapshot == nil) { answerEarly() }
            .onChange(of: session.strays(from: snapshot), initial: true) { _, strays in if strays { session.endSeek() } }
            .pageSheet(item: $activityTarget) { target in
                MacWorkOverviewDetail(reference: target.reference) { activityTarget = nil }
            }
            .pageSheet(item: $document) { document in
                FaceDocumentSheet(request: DocumentRequest(id: document.id, subject: document.subject)) { self.document = nil }
            }
    }

    @ViewBuilder private var content: some View {
        if let rowID {
            ScrollView {
                if let face = snapshot?.drawnFace {
                    if let row = face.allRows.first(where: { $0.id == rowID }) {
                        FaceView(face: PartFace(sections: [.init(id: rowID, style: .list, rows: [row])]),
                                 door: door, session: session, leaf: { Self.leaf($0) }, reading: snapshot?.pageRevision)
                    } else if page == "inbox" {
                        let reading = sessions.page(page + "/earlier:" + rowID)
                        FaceItemView(item: "earlier:" + rowID, door: appModel.pageDoor(page: page, open: { open($0, from: reading) }),
                                     session: reading, leaf: { Self.leaf($0) })
                    } else { Text("This item is no longer on \(title).").font(ShellType.label).foregroundStyle(ShellInk.quiet) }
                } else if let message = snapshot?.error?.message {
                    Text(message).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                } else if let readIssue {
                    Text(readIssue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                } else { ShellLoadingState(text: "Waiting on \(title)…") }
            }
            .padding(Self.standaloneInset)
        } else if let only {
            VStack(alignment: .leading, spacing: 0) {
                if let face = snapshot?.drawnFace {
                    FaceView(face: PartFace(sections: face.sections.filter { $0.id == only }.map { var open = $0; open.folded = nil; return open }),
                             door: door, session: session, leaf: { Self.leaf($0) }, reading: snapshot?.pageRevision)
                } else if let message = snapshot?.error?.message ?? pageIssue {
                    Text(message).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                } else if let readIssue {
                    Text(readIssue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                } else {
                    ShellLoadingState(text: "Waiting on the table…")
                }
            }
            .environment(\.boardFillsWindow, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(Self.standaloneInset)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if headScrolls { wayBack.padding(.leading, housePage ? faceStyle.headingInset : 0).pageColumn() } else { header.pageColumn() }
                if page == "memories" {
                    MemorySearchField(session: session, agentSearch: memories.of(snapshot).agentSearch)
                        .padding(.top, headScrolls ? 0 : NativeAgentSpacing.md)
                        .pageColumn()
                }
                ShellRoom(anchor: .topLeading) { place.id(page) }
            }
            .padding(.top, headScrolls ? 0 : TodayMetrics.topPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .modifier(MadePageRoom(page: page, top: headScrolls ? 0 : TodayMetrics.topPadding))
            .onChange(of: pageStage.left) { _, left in if left, appModel.wayBack?.page == page { appModel.wayBack = nil } }
        }
    }

    private var place: some View {
        let searches = page == "memories"
        let snapshot = searches ? memories.of(self.snapshot).snapshot : self.snapshot
        var drawn = snapshot == nil ? searches ? held?.searchless : held : searches ? memories.drawn : snapshot?.drawnFace
        if approvals { drawn = drawn.map { TodayView.decisions($0, waiting: appModel.waitingList) } }
        if page == "bots" { drawn = drawn?.helperIndex }
        let selected = page == "desk" ? Self.takeOpen(from: &drawn) : nil
        let shown = opening ?? (selected?.id).flatMap { closing.contains($0) ? nil : $0 }
        let opened: PartFace.Opened?
        if page != "desk" { opened = drawn?.opened }
        else if let opening, opening != selected?.id { opened = .init(link: opening, title: "") }
        else { opened = shown == nil ? nil : drawn?.opened }
        let desk = Binding(get: { shown }, set: { if $0 == nil { closeOpen(shown, selected?.id) } })
        return FaceSelectionView(snapshot: snapshot, drawn: drawn, title: title, session: session, selection: page == "desk" ? desk : nil,
                                 door: door, page: page, leaf: { Self.leaf($0) }, filters: !searches,
                                 cover: searches ? { AnyView(results(epoch: snapshot?.sourceEpoch ?? 0)) } : nil,
                                 covered: found, frame: frame(waiting: snapshot == nil && drawn == nil, head: headScrolls ? AnyView(header) : nil)) { item, row in
            switch page {
            case "desk": AnyView(deskItem(item, selected).environment(\.faceRowsPage, nil))
            case "memories": AnyView(MemoryReading(item: item, epoch: snapshot?.sourceEpoch ?? 0, open: open) { session.open = nil })
            default: AnyView(listItem(item, row))
            }
        }
        .transformPreference(AskBarOpening.self) { values in
            if values[page] == nil { values[page] = opened }
        }
        .onChange(of: selected?.id) { _, now in if now == opening { opening = nil } }
    }

    private func results(epoch: UInt64) -> some View {
        MemoriesFound(page: session, epoch: epoch, open: { open($0, from: sessions.page(MemoryPage.reading + "/found")) },
                      frame: frame(waiting: false), answered: $found)
    }

    static func takeOpen(from drawn: inout PartFace?) -> (id: String, face: PartFace)? {
        guard let face = drawn, let first = face.sections.first, first.id.hasPrefix("selected-") else { return nil }
        let end = face.sections.firstIndex { $0.tools == true } ?? face.sections.prefix(while: { $0.id.hasPrefix("selected-") }).count
        let open = Array(face.sections.prefix(end))
        drawn?.sections.removeFirst(open.count)
        let id = face.opened?.link ?? first.id
        return (id, PartFace(sections: open, columns: face.columns))
    }

    @ViewBuilder private func deskItem(_ id: String, _ selected: (id: String, face: PartFace)?) -> some View {
        if let selected, selected.id == id {
            let reading = sessions.page("desk/" + id)
            FaceView(face: selected.face, door: appModel.pageDoor(page: page, open: { open($0, from: reading) }), session: reading,
                     leaf: { Self.leaf($0) }, frame: FacePageFrame(), reading: snapshot?.pageRevision)
        } else { ShellLoadingState(text: "Opening…") }
    }

    @ViewBuilder private func listItem(_ selected: String, _ row: PartFace.Row?) -> some View {
        if let item = row.map({ row -> String? in
            guard let open = row.open, case .page(let target, item: let linked?)? = FaceLink(open), target == page else { return nil }
            return linked
        }) ?? selected {
            let reading = sessions.page(page + "/" + item)
            FaceItemView(item: item, readCall: row?.read, door: appModel.pageDoor(page: page + "/" + item, open: { open($0, from: reading) }),
                         reader: door, session: reading, leaf: { Self.leaf($0) }, frame: FacePageFrame())
                .preference(key: AskBarOpening.self, value: [page: .init(link: "page:" + page + "/" + item,
                                                                      title: row?.title ?? reading.collections.read(item)?.title ?? "")])
        } else {
            Text("This row has no item link on " + page + ".").font(ShellType.label).foregroundStyle(ShellInk.quiet)
        }
    }

    private func frame(waiting: Bool, head: AnyView? = nil) -> FacePageFrame {
        FacePageFrame(head: head, pins: !headScrolls, lead: waiting ? AnyView(standing) : nil,
                      strip: { AnyView($0.pageColumn().padding(.top, AliveMetrics.sectionSpacing)) },
                      scroll: { AnyView(dissolving($0).pageRoom()) },
                      content: { AnyView($0.padding(.bottom, quietOffscreenRead ? NativeAgentSpacing.section : NativeAgentSpacing.pageTop).pageColumn()) })
    }

    @ViewBuilder private var standing: some View {
        if isReading, let readIssue {
            Text(readIssue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
        } else if let pageIssue {
            Text(pageIssue).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
        } else {
            ShellLoadingState(text: (isReading ? "Reading " : "Waiting on ") + title + "…")
        }
    }

    private var header: some View {
        let face = snapshot == nil ? held : snapshot?.status == .ready ? snapshot?.face : nil
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if !headScrolls { wayBack }
            AlivePageHeader(title: approvals ? ActivitySection.approvals.sheetTitle : face?.title.flatMap { $0.isEmpty ? nil : $0 } ?? title,
                            line: approvals ? nil : face?.line, wrapsLine: true,
                            words: face.flatMap(Self.pointing))
                .environment(\.openURL, OpenURLAction { url in
                    guard let index = Int(url.absoluteString.dropFirst(Self.needScheme.count)), let needs = face?.needsInLine,
                          needs.indices.contains(index) else { return .discarded }
                    session.seek(row: needs[index].row)
                    return .handled
                })
        }
        .padding(.leading, housePage ? faceStyle.headingInset : 0)
    }

    @ViewBuilder private var wayBack: some View {
        if let back = appModel.wayBack, back.page == page {
            Button("Back to " + back.title) { goBack(back) }
                .buttonStyle(.plain).font(ShellType.labelMedium).foregroundStyle(ShellInk.quiet)
                .transition(NativeAgentMotion.reveal())
        }
    }

    private static let needScheme = "row:"

    private static func pointing(_ face: PartFace) -> AttributedString? {
        let needs = face.needsInLine
        guard let line = face.line, !needs.isEmpty else { return nil }
        var words = AttributedString(), at = line.startIndex
        for (index, need) in needs.enumerated() {
            words += AttributedString(String(line[at..<need.range.lowerBound]))
            var name = AttributedString(String(line[need.range]))
            name.link = URL(string: needScheme + String(index))
            name.foregroundColor = NativeAgentShell.text
            name.underlineStyle = .single
            words += name
            at = need.range.upperBound
        }
        return words + AttributedString(String(line[at...]))
    }

    private func goBack(_ back: WayBack) {
        appModel.wayBack = nil
        Task {
            do { try await MacFaceLinks.follow(back.destination) }
            catch { session.refuse(nil, error) }
        }
    }

    @ViewBuilder private func dissolving(_ content: some View) -> some View {
        let gap = headScrolls ? NativeAgentSpacing.lg : AliveMetrics.sectionSpacing
        if housePage { content.aliveScrollDissolve(gap: gap) } else { content.aliveTopDissolve(gap: gap) }
    }

    private var door: ClosureFaceDoor {
        appModel.pageDoor(page: page, open: { open($0, from: session) })
    }

    static func leaf(_ block: PartFace.Block) -> AnyView {
        if block.isTableSlice { return AnyView(MacTableSlice(block: block)) }
        if block.kind == "view", let view = block.view { return AnyView(FaceSourceView(key: block.key, view: view)) }
        if block.isMade { return AnyView(MadeStrip()) }
        guard let piece = piece(block) else {
            return AnyView(Text(block.alt ?? PartFace.Block.updateNote).font(ShellType.label).foregroundStyle(ShellInk.quiet))
        }
        if block.leaf == BoardDocument.type {
            return AnyView(PageMakeBoard(reference: piece.reference, version: piece.version, cards: block.cards ?? [:], choices: block.choices ?? [])
                .id(piece.reference))
        }
        return AnyView(PageMakePreview(reference: piece.reference, version: piece.version))
    }

    static func piece(_ block: PartFace.Block) -> (reference: String, version: String)? {
        guard block.kind == "leaf", block.key.hasPrefix("piece:"), let reference = block.ref, let version = block.revision else { return nil }
        return (reference, version)
    }

    private func answerEarly() {
        guard let early, snapshot != nil else { return }
        self.early = nil
        let current = page == "bots" ? snapshot?.drawnFace?.helperIndex : snapshot?.drawnFace
        if current?.allRows.contains(where: { $0.open == early.link || $0.actions?.contains { $0.open == early.link } == true }) == true {
            open(early.link, from: early.from)
        } else { _ = early.from.takeTouched() }
    }

    private func open(_ pressed: String, from owner: FacePageSession) {
        if held != nil, owner === session { return early = (pressed, owner) }
        let touched = owner.takeTouched()
        Task {
            do {
                _ = try await MacFaceLinks.follow(pressed, appModel: appModel, activity: activity, here: { target, item in
                    guard target == page, let item else { return false }
                    switch page {
                    case "personality": try PersonalityFaceDestinations.open(item)
                    case "memories":
                        guard MemoriesFaceTarget(row: item)?.reads == true else { return false }
                        hand(touched)
                        session.open = item
                    case "desk": openOnDesk(pressed, item: item, touched, from: owner)
                    default:
                        if snapshot?.drawnFace?.detail != nil { hand(touched); session.open = item }
                        else if snapshot?.drawnFace?.allRows.contains(where: { $0.id == item && ($0.open != pressed || $0.expands == true) }) == true { session.seek(row: item) }
                        else { document = PageDocument(id: UUID(), subject: .opened(page: page, item: item)) }
                    }
                    return true
                }) { activityTarget = ActivityTarget(reference: $0) }
            } catch { owner.refuse(touched, error) }
        }
    }

    private func hand(_ touched: FaceItemID?) { if let touched { session.touch(touched) } }

    private func openOnDesk(_ link: String, item: String, _ touched: FaceItemID?, from owner: FacePageSession) {
        let drawn = snapshot?.drawnFace
        var board = drawn
        let was = Self.takeOpen(from: &board)?.id
        if item.hasPrefix("execution:") || drawn?.allRows.contains(where: { $0.open == link }) == true {
            let still = opening == nil && closing.isEmpty && was == link
            closing = []
            opening = still ? nil : link
            hand(touched)
        }
        actOnDesk("open", item) { error in
            let waited = opening == link
            if waited { opening = nil }
            if let error { return owner.refuse(touched, error) }
            var face = snapshot?.drawnFace
            let now = Self.takeOpen(from: &face)?.id
            if waited, now == nil || now == was && was != link {
                owner.refuse(touched, PartCallError(code: "item_unavailable", message: "The Desk did not open this. Try it again."))
            }
        }
    }

    private func closeOpen(_ shown: String?, _ selected: String?) {
        let closed = Set([shown, selected].compactMap { $0 })
        closing = closed
        opening = nil
        actOnDesk("select", "board") { error in
            if error != nil || closing == closed { closing = [] }
            if let error { session.refuse(session.selection, error) }
        }
    }

    private func actOnDesk(_ command: String, _ handle: String, settled: @escaping ((any Error)?) -> Void) {
        let before = deskActs
        deskActs = Task {
            await before?.value
            do {
                try FaceWindowReply.check(await appModel.client.act(.deskCommand(.init(command: command, handle: handle, arguments: [:]))))
                settled(nil)
            } catch { settled(error) }
        }
    }
}

extension AppModel {
    func documentPresentation(_ subject: DocumentSubject) async throws -> FaceDocumentPresentation {
        let reply = try await client.act(.requestDocument(.init(id: UUID(), subject: subject, presentation: true)))
        guard case .documentPresentation(let presentation) = reply else {
            try FaceWindowReply.check(reply)
            throw PartCallError(code: "document_unconfirmed", message: "The document owner did not return its presentation.")
        }
        return presentation
    }

    func pageDoor(page: String, within whole: String? = nil, open: @escaping (String) -> Void,
                  canAct: @escaping @MainActor () -> Bool = { true }, acted: @escaping @MainActor () -> Void = {}) -> ClosureFaceDoor {
        let client = client, whole = whole ?? page
        return ClosureFaceDoor(open: open, read: { request in
            let reply = try FaceWindowReply.value(await client.act(.requestDocument(.init(id: request.id,
                subject: .pageItem(page: page, item: request.key), expectedCall: request.expectedCall, textOnly: true))))
            guard case .string(let text) = reply else {
                throw PartCallError(code: "document_unconfirmed", message: "The document owner did not return its text.")
            }
            return text
        }, pageRead: { request in
            let reply = try await client.act(.requestDocument(.init(id: request.id,
                subject: .pageItem(page: page, item: request.key), pageRead: request)))
            guard case .pageRead(let face) = reply else {
                try FaceWindowReply.check(reply)
                throw PartCallError(code: "document_unconfirmed", message: "The page owner did not return its presentation.")
            }
            return face
        }, releaseFace: { request in
            do {
                try FaceWindowReply.check(await client.act(.requestDocument(.init(id: request.id, subject: .pageItem(page: page, item: request.key),
                                                                                 pageRead: request, release: true))))
            } catch { self.setFailureStatus(error, action: "release the page") }
        }, scope: { item in self.pageDoor(page: page + "/" + item, within: whole, open: open, canAct: canAct, acted: acted) }, hand: { [weak self] in
            guard let self else { return nil }
            let pane = PageFaceKey.shelved(whole) == nil ? PageFaceKey.paneParts(whole)?.session : nil
            if pane == nil, let bar = (NSApp.currentEvent?.window ?? NSApp.keyWindow).flatMap(ShellAskBarPlace.bar(in:)) {
                return (hand: bar.hand, page: whole)
            }
            return hand(in: pane ?? activeChatSessionId).map { (hand: $0, page: whole) }
        }, perform: { submission in
            guard canAct() else {
                return .interrupted(WireFailure(code: "conversation_selection_changed", message: "The selected conversation changed.",
                                                cause: nil, effects: .none))
            }
            let outcome: FaceActOutcome
            do {
                outcome = try FaceActOutcome.reply(await client.protectedAct(.pageAct(.init(
                    page: page, row: submission.row, action: submission.action,
                    value: submission.values.map(PartFace.Value.object) ?? submission.value.map(PartFace.Value.string),
                    expectedRevision: submission.formRevision, expectedCall: submission.expectedCall, answers: true,
                    operation: submission.id, undoOf: submission.undoOf, checking: submission.checking,
                    inHand: submission.inHand))))
            } catch { outcome = .interrupted(error) }
            if outcome.accepted { acted() }
            return outcome
        })
    }
}

enum MacFaceLinks {
    @MainActor static func follow(_ destination: FaceDestination) async throws {
        _ = try await ApplicationLifetime.shared.navigate(.init(destination: destination, policy: .foreground), byPerson: true)
    }

    @MainActor static func goTo(_ held: InHand) -> Bool {
        guard held.kind == .item, let place = held.page, case .page(let page, let item)? = FaceLink(place) else { return false }
        show(.init(page: page, item: item, session: nil, message: nil))
        return true
    }

    @MainActor static func show(_ destination: FaceDestination) {
        Task {
            do { try await follow(destination) }
            catch { SystemToastCenter.shared.push(error: error.localizedDescription) }
        }
    }

    @MainActor static func open(_ own: String, _ appModel: AppModel) {
        Task {
            do { try await followOwn(own, appModel) }
            catch { SystemToastCenter.shared.push(error: error.localizedDescription) }
        }
    }

    @MainActor static func followOwn(_ own: String, _ appModel: AppModel) async throws {
        if own.hasPrefix("file:") { try MacOpening.open(path: String(own.dropFirst("file:".count))) }
        else { _ = try await follow(own, appModel: appModel, card: { _ in }) }
    }

    @MainActor static func follow(_ link: String, appModel: AppModel, activity: ((ActivitySection) -> Void)? = nil,
                                  here: (String, String?) throws -> Bool = { _, _ in false },
                                  card: (WorkOverviewReference) -> Void) async throws -> String? {
        guard let link = try appModel.takingReply(link) else { return nil }
        guard let target = FaceLink(link) else { throw PartCallError(code: "bad_link", message: "This row has no supported destination.") }
        switch target {
        case .chat(let id):
            _ = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: "chat", item: nil, session: id, message: nil), policy: .foreground), byPerson: true)
        case .message(let id, let session):
            _ = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: "chat", item: nil, session: session, message: id), policy: .foreground), byPerson: true)
        case .dream(let date):
            ApplicationLifetime.shared.request(.savedThing(.dream(date)))
        case .page(let page, let item):
            if page == "work-file", let item {
                let reply = try await appModel.client.act(.deskCommand(.init(command: "work.file", handle: item, arguments: [:])))
                guard case .string(let path) = try FaceWindowReply.value(reply) else {
                    throw PartCallError(code: "output_unavailable", message: "I couldn't find this file.")
                }
                try MacOpening.open(path: path)
                return nil
            }
            if page == "desk", let made = item.flatMap(PageFaceKey.madeRef) {
                MadeHand.show(made, version: item.flatMap(PageFaceKey.madeVersion).map(String.init), appModel)
                return nil
            }
            if page == "today", let item, let section = ActivitySection(rawValue: item) {
                if let activity, section != .memoryProposals { activity(section) }
                else { ApplicationLifetime.shared.request(.activity(section)) }
                return nil
            }
            if let thread = ShellPane(page: page, item: item) {
                ApplicationLifetime.shared.request(.thread(thread))
                return nil
            }
            if try here(page, item) { return nil }
            let reply = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: page, item: item, session: nil, message: nil), policy: .foreground), byPerson: true)
            if case .navigation(let receipt) = reply { return receipt.destination?.page }
            return nil
        case .approval(let id):
            let session = appModel.waitingList.matter(id)?.session
            if session == nil { card(.init(kind: .approval, id: id)) }
            else if try await !standsInConversation(id, appModel) { card(.init(kind: .approval, id: id)) }
        case .card(let id):
            let matter = appModel.waitingList.matter(id)
            if let matter, matter.session == nil { card(.init(kind: .inbox, id: matter.card ?? id)) }
            else if try await !standsInConversation(id, appModel) { card(.init(kind: .inbox, id: matter?.card ?? id)) }
        case .url(let url), .letter(let url):
            try MacOpening.open(url)
        case .internetAccounts:
            guard let pane = URL(string: FaceLink.internetAccountsPane) else { return nil }
            try MacOpening.open(pane)
        }
        return nil
    }

    @MainActor private static func standsInConversation(_ id: String, _ appModel: AppModel) async throws -> Bool {
        do {
            try FaceWindowReply.check(await appModel.client.act(.openCard(id: id)))
            return true
        } catch let failure as WireFailure where failure.code == "card_conversation_unavailable" { return false }
    }
}

enum FaceWindowReply {
    static func check(_ reply: FaceActReply) throws {
        switch reply {
        case .refused(let failure), .failed(let failure): throw failure
        case .committed(let result):
            if let failure = result.publicationFailure { throw failure }
        case .acknowledged, .accepted, .result, .observation: break
        default:
            throw PartCallError(code: "unexpected_face_reply", message: "The body returned a different command's reply.")
        }
    }

    static func committed(_ reply: FaceActReply) throws -> CommittedResult {
        try check(reply)
        switch reply {
        case .committed(let result): return result
        default:
            throw WireFailure(code: "effect_unconfirmed", message: "The body has not confirmed this change.",
                              cause: nil, effects: .unknown)
        }
    }

    static func value(_ reply: FaceActReply) throws -> PartFace.Value {
        try check(reply)
        switch reply {
        case .result(let value): return value
        case .committed(let result): return result.value
        default: throw PartCallError(code: "unexpected_face_reply", message: "The body did not return the requested value.")
        }
    }

    static func message(_ reply: FaceActReply) throws -> String? {
        try check(reply)
        switch reply {
        case .acknowledged, .accepted: return nil
        case .result(.string(let text)): return text
        case .committed(let result):
            if case .string(let text) = result.value { return text }
            return nil
        case .result(.null): return nil
        default: throw PartCallError(code: "unexpected_face_reply", message: "The body did not return this command's outcome.")
        }
    }
}

struct FaceReadStatus: View {
    let state: FaceReadState?
    @Environment(\.font) private var font
    @Environment(\.faceObservationIssue) private var observationIssue
    @Environment(\.facePageStage) private var pageStage
    private var pageShown: Bool { pageStage.shown }

    var body: some View {
        Group {
            switch state {
            case .waiting(let on): waiting("Waiting on " + on + "…")
            case .unavailable(let failure):
                Text(failure.localizedDescription).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            case .ready: EmptyView()
            case nil: waiting("Waiting…")
            }
        }
        .font(font ?? ShellType.label)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func waiting(_ words: String) -> some View {
        if observationIssue == nil {
            HStack(spacing: NativeAgentSpacing.sm) {
                ProgressView(value: pageShown ? nil : 0.0).progressViewStyle(.circular).controlSize(.small)
                Text(words).foregroundStyle(ShellInk.quiet)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

extension EnvironmentValues {
    @Entry var faceObservationIssue: String? = nil
}

struct FaceObservation: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.facePageStage) private var pageStage
    @State private var subscription = FaceObservationSubscription()
    @State private var held: String? = nil
    @Environment(\.faceObservationIssue) private var enclosingIssue
    let demand: FaceDemand?
    let reported: Binding<String?>?

    init(demand: FaceDemand?, reported: Binding<String?>? = nil) {
        self.demand = demand
        self.reported = reported
    }

    private var active: FaceDemand? {
        guard !quietOffscreenRead, let demand else { return nil }
        if case .key(.page) = demand { return pageStage.left && !pageStage.reached ? nil : demand }
        return pageStage.left || pageStage.folded && demand.isLook ? nil : demand
    }

    func body(content: Content) -> some View {
        let live = active
        content.environment(\.faceObservationIssue, reported?.wrappedValue ?? held ?? enclosingIssue).safeAreaInset(edge: .bottom) {
            if reported == nil, let held { FaceObservationIssue(text: held) }
        }
        .task(id: live) {
            guard let live else { return }
            report(nil)
            do { try await subscription.observe(live, client: appModel.client, stage: pageStage) }
            catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                report(FaceActionFeedback.message(error, action: "observe this presentation"))
            }
        }
        .onChange(of: demand?.viewKey, initial: true) { _, key in subscription.read(key, in: appModel.face) }
    }

    private func report(_ issue: String?) {
        if let reported { reported.wrappedValue = issue } else { held = issue }
    }
}

struct FaceObservationIssue: View {
    let text: String

    var body: some View {
        Text(text).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled).padding(NativeAgentSpacing.md)
    }
}

@MainActor final class FaceObservationSubscription {
    private var held: Task<Void, Error>?
    private var releaseFailure: WireFailure?
    private var reading: (key: FaceKey, feed: FaceFeed)?

    isolated deinit { if let reading { reading.feed.release(reading.key) } }

    func read(_ key: FaceKey?, in feed: FaceFeed) {
        guard key != reading?.key else { return }
        if let reading { reading.feed.release(reading.key) }
        reading = key.map { ($0, feed) }
        if let key { feed.hold(key) }
    }

    func observe(_ demand: FaceDemand, client: any FaceClient, stage: FaceStage? = nil) async throws {
        let previous = held
        previous?.cancel()
        let next = Task {
            _ = await previous?.result
            if let releaseFailure { throw releaseFailure }
            try Task.checkCancellation()
            let id = UUID()
            var issue: (any Error)?
            do {
                let watching: FaceStage?
                let initial: FaceDemand
                if case .key(.page(let page)) = demand, let stage {
                    watching = stage
                    initial = stage.shown ? demand : .pageAhead(page)
                } else {
                    watching = nil
                    initial = demand
                }
                let reply = try await client.act(.observe(id: id, demand: initial))
                try FaceWindowReply.check(reply)
                guard case .observation(let confirmed) = reply, confirmed == id else {
                    throw PartCallError(code: "observation_unconfirmed", message: "The body did not confirm the requested observation.")
                }
                if let watching {
                    var seen = initial == demand
                    for await shown in Observations({ watching.shown }) {
                        guard !Task.isCancelled else { break }
                        if shown == seen { continue }
                        try await client.act(.pageSight(id: id, seen: shown)).checkedAcknowledgement()
                        seen = shown
                    }
                } else {
                    let (lifetime, end) = AsyncStream<Void>.makeStream()
                    defer { end.finish() }
                    for await _ in lifetime { }
                }
            } catch is CancellationError {
            } catch { if !Task.isCancelled { issue = error } }
            let release = Task { try await client.act(.unobserve(id: id)).checkedAcknowledgement() }
            do { try await release.value }
            catch {
                let failure = WireFailure(code: "observation_release_failed", message: "The presentation could not release its body reader.",
                    cause: error.localizedDescription, effects: .unknown)
                releaseFailure = failure
                throw failure
            }
            if let issue { throw issue }
        }
        held = next
        defer { if held == next { held = nil } }
        try await withTaskCancellationHandler { try await next.value } onCancel: { next.cancel() }
    }
}

struct FaceDocumentSheet: View {
    @Environment(AppModel.self) private var appModel
    let request: DocumentRequest
    let onDone: () -> Void
    var body: some View {
        PageSheetHost(title: "Document", onDone: onDone) {
            FaceDocumentReader(identity: request.id, presentation: { _ in try await appModel.documentPresentation(request.subject) })
            .padding(NativeAgentSpacing.lg)
            .scrollsInPlace()
        }
    }
}
