import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `FacePageView.swift` | Page slots, answering doors and document demands, a leaf or view block handed to what draws it; a page `FaceFence.keepsMain` does not keep (not Trust, the Inbox, a single item's sheet or the approvals list) drawn in the house look (`facePageKit`) with its name handed to the fence (`facePageName`), its summary on its sections' heading edge and its scrolling rows dissolving at both edges, a fenced page as before; a scrolling page builds only the rows on screen and hands its rows the scroll that reveals one by its item (`faceScroll`), and a page shown again starts from the drawing its sessions hold (`FaceDrawing`); `FaceObservation` holds its body reader only while its page is shown or reached for (`facePageStage`) and a page's waiting spinner is still while it is hidden; MacFaceLinks owns destinations |

struct FacePageView: View {
    static let standaloneInset = NativeAgentSpacing.pageInset
    let page: String
    var only: String? = nil
    var rowID: String? = nil
    var reading: SidebarItem? = nil
    var readsAlways = false
    var approvals = false
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.quietCaptureSession) private var capture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.faceStyle) private var faceStyle
    @State private var feedback: String?
    @State private var ownReadIssue: String?
    private var readIssue: String? { ownReadIssue }
    @State private var topRequest = UUID()
    @State private var activityTarget: ActivityTarget?
    @State private var document: PageDocument?
    @State private var selectedItem: String?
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
    private var title: String { QuietPages.page(named: page)?.title ?? page }
    private var isReading: Bool { readsAlways || reading.map { appModel.panelIsReading($0) } ?? false }
    private var readsInPlace: Bool { snapshot == nil && rowID == nil && only == nil && isReading }
    private var housePage: Bool { !FaceFence.keepsMain(page: page, item: rowID, approvals: approvals) }
    private var bottomDissolve: CGFloat { quietOffscreenRead ? 0 : AliveMetrics.sectionSpacing }
    private var showsIssueInPlace: Bool { readsInPlace || (snapshot?.drawnFace == nil && (rowID != nil || only != nil)) }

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
            .environment(\.facePageName, page)
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: [.top, .bottom])
            .authoredSecretEntry(page: page)
            .safeAreaInset(edge: .bottom) {
                if let readIssue, !showsIssueInPlace { FaceObservationIssue(text: readIssue) }
            }
            .modifier(FaceObservation(demand: .key(.page(page)), reported: $ownReadIssue)).environment(\.boardPage, page)
            .onAppear { FaceLinkLog.during = .mount(page: page) }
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
                                 door: door, session: session, leaf: { Self.leaf($0) })
                    } else { Text("This item is no longer on \(title).").font(ShellType.label).foregroundStyle(ShellInk.quiet) }
                } else if let message = snapshot?.error?.message {
                    Text(message).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                } else if let readIssue {
                    Text(readIssue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                } else { ShellLoadingState(text: "Waiting on \(title)…") }
                if let feedback { linkFeedback(feedback) }
            }
            .padding(Self.standaloneInset)
        } else if let only {
            VStack(alignment: .leading, spacing: 0) {
                if let face = snapshot?.drawnFace {
                    FaceView(face: PartFace(sections: face.sections.filter { $0.id == only }.map { var open = $0; open.folded = nil; return open }),
                             door: door, session: session, leaf: { Self.leaf($0) })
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
        } else if let snapshot, let face = snapshot.drawnFace, face.detail != nil || face.sections.contains(where: { $0.more != nil }) {
            collection(snapshot, face: face)
        } else { scrollingContent }
    }

    @ViewBuilder private func collection(_ snapshot: PartFaceSnapshot, face: PartFace) -> some View {
        if face.detail != nil {
            let combined = PartFace(title: face.title, line: face.line, sections: snapshot.drawnLevers + face.sections, detail: face.detail)
            FaceSelectionView(face: combined, session: session, selection: $selectedItem, door: door, page: page,
                              leaf: { Self.leaf($0) }) { selected, row in
                var item = selected
                if let row {
                    guard let open = row.open, case .page(let target, item: let linked?)? = FaceLink(open), target == page else {
                        return AnyView(Text("This row has no item link on " + page + ".").font(ShellType.label).foregroundStyle(ShellInk.quiet))
                    }
                    item = linked
                }
                return AnyView(FaceItemView(item: item, readCall: row?.read, door: appModel.pageDoor(page: page + "/" + item, open: self.open),
                                           reader: door, session: sessions.page(page + "/" + item), leaf: { Self.leaf($0) }))
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                pinnedHeader
                if let feedback {
                    linkFeedback(feedback)
                        .pageColumn()
                        .padding(.top, AliveMetrics.sectionSpacing)
                }
                dissolving(List {
                    FaceView(snapshot: snapshot, title: title, header: false, door: door, session: session, leaf: { Self.leaf($0) })
                }
                .faceList()
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollPosition(id: Binding(get: { session.scrollAnchor }, set: { session.scrollAnchor = $0 }), anchor: .top))
                .pageScrollColumn()
                .environment(\.faceListColumnWidth, TodayMetrics.contentWidth)
                .contentMargins(.bottom, quietOffscreenRead ? NativeAgentSpacing.section : NativeAgentSpacing.pageTop, for: .scrollContent)
            }
            .padding(.top, TodayMetrics.topPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder private var pinnedHeader: some View {
        let face = snapshot?.status == .ready ? snapshot?.face : nil
        AlivePageHeader(title: face?.title.flatMap { $0.isEmpty ? nil : $0 } ?? title, line: face?.line, wrapsLine: true)
            .padding(.leading, housePage ? faceStyle.headingInset : 0)
            .pageColumn()
    }

    @ViewBuilder private func dissolving(_ content: some View) -> some View {
        if housePage { content.aliveScrollDissolve(gap: AliveMetrics.sectionSpacing, bottom: bottomDissolve) }
        else { content.aliveTopDissolve(gap: AliveMetrics.sectionSpacing) }
    }

    private var scrollingContent: some View {
        VStack(alignment: .leading, spacing: 0) {
        pinnedHeader
        ShellRoom(anchor: .topLeading) {
        dissolving(ScrollViewReader { reader in
        ScrollView {
            VStack(alignment: .leading, spacing: AliveMetrics.sectionSpacing) {
                if readsInPlace {
                    if let readIssue {
                        Text(readIssue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                    } else if pageIssue == nil {
                        ShellLoadingState(text: "Reading " + title + "…")
                    }
                }
                if let snapshot {
                    FaceView(snapshot: snapshot, title: title, header: false, door: door, session: session, leaf: { Self.leaf($0) }).id(page)
                        .environment(\.faceScroll, FaceScroll { reader.scrollTo($0) })
                } else if let pageIssue {
                    Text(pageIssue).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
                } else if !isReading {
                    ShellLoadingState(text: "Waiting on " + title + "…")
                }
                if let feedback { linkFeedback(feedback) }
            }
            .padding(.bottom, quietOffscreenRead ? NativeAgentSpacing.section : NativeAgentSpacing.pageTop)
            .pageColumn()
            .id("face-top")
        }
        .scrollPosition(id: Binding(get: { session.scrollAnchor }, set: { session.scrollAnchor = $0 }), anchor: .top)
        .onChange(of: topRequest) {
            withAnimation(Animation.respecting(NativeAgentMotion.scrollJump, reduceMotion: reduceMotion)) { reader.scrollTo("face-top", anchor: .top) }
        }
        })
        .pageScrollColumn()
        }
        }
        .padding(.top, TodayMetrics.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func linkFeedback(_ words: String) -> some View {
        Text(words).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var door: ClosureFaceDoor {
        appModel.pageDoor(page: page, open: open)
    }

    static func leaf(_ block: PartFace.Block) -> AnyView {
        if block.isTableSlice { return AnyView(MacTableSlice(block: block)) }
        if block.kind == "view", let view = block.view { return AnyView(FaceSourceView(key: block.key, view: view)) }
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

    private func open(_ link: String) {
        feedback = nil
        Task {
            do {
                if page == "personality", case .page("personality", item: let item?)? = FaceLink(link) {
                    try PersonalityFaceDestinations.open(item)
                    return
                }
                if snapshot?.drawnFace?.detail != nil, case .page(let target, item: let item?)? = FaceLink(link), target == page {
                    selectedItem = item
                    return
                }
                if case .page(let target, item: let item?)? = FaceLink(link), target == page, page != "desk", page != "memories" {
                    document = PageDocument(id: UUID(), subject: .pageItem(page: page, item: item))
                    return
                }
                if page == "desk", case .page("desk", item: let item?)? = FaceLink(link) {
                    feedback = try FaceWindowReply.message(await appModel.client.act(.deskCommand(.init(
                        command: "open", handle: item, arguments: [:]))))
                    topRequest = UUID()
                    return
                }
                let opened = try await MacFaceLinks.follow(link, appModel: appModel) { activityTarget = ActivityTarget(reference: $0) }
                if opened == page { topRequest = UUID() }
            } catch { feedback = error.localizedDescription }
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

    func pageDoor(page: String, open: @escaping (String) -> Void, canAct: @escaping @MainActor () -> Bool = { true }) -> ClosureFaceDoor {
        let client = client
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
        }, scope: { item in self.pageDoor(page: page + "/" + item, open: open, canAct: canAct) }, perform: { submission in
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
                    expectedPageRevision: submission.expectedPageRevision))))
            } catch { outcome = .interrupted(error) }
            return outcome
        })
    }
}

enum MacFaceLinks {
    @MainActor static func follow(_ destination: FaceDestination) async throws {
        _ = try await ApplicationLifetime.shared.navigate(.init(destination: destination, policy: .foreground), byPerson: true)
    }

    @MainActor static func follow(_ link: String, appModel: AppModel, here: (String, String?) -> Bool = { _, _ in false },
                                  card: (WorkOverviewReference) -> Void) async throws -> String? {
        guard let target = FaceLink(link) else { throw PartCallError(code: "bad_link", message: "This row has no supported destination.") }
        switch target {
        case .chat(let id):
            _ = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: "chat", item: nil, session: id, message: nil), policy: .foreground), byPerson: true)
        case .dream(let date):
            ApplicationLifetime.shared.request(.savedThing(.dream(date)))
        case .page(let page, let item):
            if here(page, item) { return nil }
            if page == "today", let item, let section = ActivitySection(rawValue: item) {
                ApplicationLifetime.shared.request(.activity(section))
                return nil
            }
            let reply = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: page, item: item, session: nil, message: nil), policy: .foreground), byPerson: true)
            if case .navigation(let receipt) = reply { return receipt.destination?.page }
            return nil
        case .approval(let id): card(.init(kind: .approval, id: id))
        case .card(let id):
            try FaceWindowReply.check(await appModel.client.act(.openCard(id: id)))
        case .url(let url):
            guard NSWorkspace.shared.open(url) else {
                throw PartCallError(code: "url_unavailable", message: "The browser could not open this web link.")
            }
        }
        return nil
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
    private var pageShown: Bool { pageStage.shown }
    @State private var subscription = FaceObservationSubscription()
    @State private var held: String? = nil
    @Environment(\.faceObservationIssue) private var enclosingIssue
    let demand: FaceDemand?
    let reported: Binding<String?>?

    init(demand: FaceDemand?, reported: Binding<String?>? = nil) {
        self.demand = demand
        self.reported = reported
    }

    func body(content: Content) -> some View {
        let live: FaceDemand? = quietOffscreenRead ? nil : pageShown ? demand : pageStage.reached ? demand.flatMap(Self.ahead) : nil
        content.environment(\.faceObservationIssue, reported?.wrappedValue ?? held ?? enclosingIssue).safeAreaInset(edge: .bottom) {
            if reported == nil, let held { FaceObservationIssue(text: held) }
        }.task(id: live) {
            guard let live else { return }
            report(nil)
            do { try await subscription.observe(live, client: appModel.client) }
            catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                report(FaceActionFeedback.message(error, action: "observe this presentation"))
            }
        }
    }

    private func report(_ issue: String?) {
        if let reported { reported.wrappedValue = issue } else { held = issue }
    }

    private static func ahead(_ demand: FaceDemand) -> FaceDemand? {
        if case .key(.page(let page)) = demand { .pageAhead(page) } else { nil }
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

    func observe(_ demand: FaceDemand, client: any FaceClient) async throws {
        let previous = held
        previous?.cancel()
        let next = Task {
            _ = await previous?.result
            if let releaseFailure { throw releaseFailure }
            try Task.checkCancellation()
            let id = UUID()
            var issue: (any Error)?
            do {
                let reply = try await client.act(.observe(id: id, demand: demand))
                try FaceWindowReply.check(reply)
                guard case .observation(let confirmed) = reply, confirmed == id else {
                    throw PartCallError(code: "observation_unconfirmed", message: "The body did not confirm the requested observation.")
                }
                let (lifetime, end) = AsyncStream<Void>.makeStream()
                defer { end.finish() }
                for await _ in lifetime { }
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
