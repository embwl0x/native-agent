import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptViewPlace.swift` | A shown view in its place in the conversation: live through the pane's one session, door and slot while that showing is held and in sight (out of sight it stands at the same height with its session, its page, movie or mockup taken out of the window whole (`FaceSourcePages`) and nothing of it moving; no demand then, nor while another host draws it, so no interval reads), at the column's width and its natural height up to a ceiling and then scrolling inside; Send under it when it has controls, "Ask about this" in its menu, and Keep, Take out and Close as quiet words on hover or keyboard focus, always there to accessibility and in its menu; dragged out by its title onto the desktop in the HUD (`ViewCarry`); one quiet line that says where it is and brings it back while it is taken out or rests in the card; and its still with its time, links and chart readings working, once the showing has ended (not while the user is dragging something in it: it stands live until they let go, a newer showing taking what they set); one that could not come back says why under its still, with Open again and Let go; a still come into sight is asked for once (`sightView`), which wakes a waiting showing or opens its pictures |

struct TranscriptViewPlace: View {
    let drawing: ViewDrawing
    let inSight: Bool
    let open: (String) -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.asksAbout) private var asksAbout
    @State private var settled = FacePageSession()
    @State private var last: PartFace?
    @State private var stood: PartFaceSnapshot?
    @State private var sighted: ViewDrawing?
    @State private var issue: String?
    @State private var asking = false

    private var page: String { drawing.page }
    private var seen: Bool { inSight && chatStage.shown && !quietOffscreenRead }

    var body: some View {
        let slot = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)
        let held = slot?.version == drawing.view.showing ? slot : nil
        let session = quietOffscreenRead ? nil : appModel.paneSessions.session(page, live: held != nil)
        let live = held ?? (session?.dragging == true ? stood : nil)
        let still = sighted ?? drawing
        let due = live == nil && seen && sighted == nil && (drawing.ended == nil || !drawing.face.sources.isEmpty)
        Group {
            if let live, let host = live.host {
                TranscriptViewAway(page: page, title: drawing.view.title, host: host, levers: live.levers ?? [])
            } else if let live, let session, let face = live.drawnFace {
                TranscriptViewLive(page: page, snapshot: live, face: face, session: session, seen: seen, open: open)
            } else {
                ViewPlate(title: drawing.view.title, line: FaceLineView(last?.resting ?? still.face, session: settled), dragged: nil) {
                    if let ended = still.ended {
                        Text("as of " + Self.time(ended)).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                    }
                } content: {
                    FaceView(face: ViewPlateRoom.body(last?.resting ?? still.face), door: ReadOnlyFaceDoor(open: open), session: settled,
                             leaf: { FacePageView.leaf($0) }, filters: false)
                        .environment(\.faceHoldsDocuments, false)
                        .onChange(of: still.at, initial: true) {
                            settled.attention.reading(still, hand: appModel.pageDoor(page: page, open: open).hand)
                        }
                } foot: {
                    if let fault = still.fault {
                        Text("This view could not come back: " + fault).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
                        Button("Open again") { ask(.open) }.buttonStyle(.shellPlain).font(ShellType.labelSemibold).disabled(asking)
                        Button("Let go") { ask(.letGo) }.buttonStyle(.shellPlain).font(ShellType.label).disabled(asking)
                            .help("Keep only this last drawing")
                    }
                }
                    .contextMenu {
                        if let asksAbout { Button("Ask about this") { asksAbout(InHand(.view, line: drawing.view.title, message: "", page: page)) } }
                    }
            }
        }
        .onChange(of: live?.drawnFace, initial: true) { _, now in
            if let now { (last, stood) = (now, live) }
        }
        .onChange(of: drawing) { (last, sighted) = (nil, nil) }
        .task(id: due ? drawing.view.showing : nil) {
            if due { await sight(.sight) }
        }
        .onChange(of: live?.version) { old, now in
            guard old != nil, now == nil, let id = PageFaceKey.paneParts(page)?.id,
                  PaneLook.kept(id, of: page, appModel: appModel) != nil else { return }
            appModel.systemToasts.push(success: "Kept \u{201C}\(drawing.view.title)\u{201D} as a page.")
        }
        .modifier(FaceObservation(demand: live != nil && live?.host == nil && seen ? .key(.page(page)) : nil, reported: $issue))
        if let issue { FaceObservationIssue(text: issue) }
    }

    private func ask(_ ask: ViewAsk) {
        asking = true
        Task {
            await sight(ask)
            asking = false
        }
    }

    private func sight(_ ask: ViewAsk) async {
        guard let session = PageFaceKey.paneParts(page)?.session else { return }
        do {
            let reply = try await appModel.client.act(.sightView(session: session, view: drawing.view, ask: ask))
            try Task.checkCancellation()
            switch reply {
            case .view(let still): sighted = still
            case .failed(let failure), .refused(let failure): issue = failure.message
            default: return
            }
        } catch is CancellationError { return }
        catch { issue = error.localizedDescription }
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }
}

private struct TranscriptViewLive: View {
    let page: String
    let snapshot: PartFaceSnapshot
    let face: PartFace
    let session: FacePageSession
    let seen: Bool
    let open: (String) -> Void
    @Environment(AppModel.self) private var appModel
    @State private var host = UUID()
    @Environment(\.asksAbout) private var asksAbout
    @State private var hovering = false
    @FocusState private var focused: String?

    var body: some View {
        let levers = ViewLevers(snapshot.levers ?? [])
        let door = appModel.pageDoor(page: page, open: open)
        let presented = FacePageSession.Presented(version: snapshot.version, revision: snapshot.pageRevision, face: ViewPlateRoom.body(face))
        let quiet = levers.quiet.filter { $0.id != "pane.out" || ViewTakeOut.hasPlace(appModel) }
        ViewPlate(title: levers.title ?? face.title ?? "", line: FaceLineView(face, session: session), dragged: levers.out == nil ? nil : { @MainActor point in
            if let point { ViewCarry.lift(page, at: point, levers: levers, appModel: appModel) } else { ViewCarry.release(page) }
        }) {
            HStack(spacing: 0) {
                ForEach(quiet) { action in
                    Button(action.label) { act(action, levers: levers, door: door) }
                        .buttonStyle(.shellPlain)
                        .font(ShellType.label)
                        .disabled(action.unavailable != nil)
                        .help(action.unavailable ?? action.label)
                        .focused($focused, equals: action.id)
                        .ownControl(OwnControlName.lever(action.id))
                }
            }
            .opacity(hovering || focused != nil ? 1 : 0.02)
        } content: {
            FaceView(face: ViewPlateRoom.body(face), door: door, session: session, leaf: { FacePageView.leaf($0) })
                .faceStage(\.facePageStage, shown: seen)
        } foot: {
            if let send = levers.send {
                Button(send.label) { act(send, levers: levers, door: door) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelSemibold)
                    .disabled(send.unavailable != nil || session.busy(levers.item))
                    .help(send.unavailable ?? "Send this to the agent")
                    .ownControl(.paneSend)
            }
            if let trouble = session.unsure(levers.item)?.said() ?? session.trouble(levers.item)?.localizedDescription {
                Text(trouble).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
            }
            if session.unsure(levers.item) != nil {
                Button("Check") { session.check(levers.item, door: door) }.buttonStyle(.shellPlain).font(ShellType.labelSemibold)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if let asksAbout { Button("Ask about this") { asksAbout(InHand(.view, line: levers.title ?? face.title ?? "", message: "", page: page)) } }
            ForEach(quiet) { action in
                Button(action.label) { act(action, levers: levers, door: door) }.disabled(action.unavailable != nil)
            }
        }
        .onAppear {
            appModel.paneSessions.present(page, by: host, presented, claiming: true)
            session.tells(door)
        }
        .onChange(of: presented) { _, now in appModel.paneSessions.present(page, by: host, now) }
        .onChange(of: seen ? snapshot.version : nil, initial: true) { old, now in
            PaneLook.unmount(page, old)
            PaneLook.mount(page, now)
        }
        .onDisappear {
            if appModel.paneSessions.leave(page, by: host) { PaneLook.unmount(page, snapshot.version) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { PaneLook.column = $0 }
    }

    private func act(_ action: PartFace.Action, levers: ViewLevers, door: ClosureFaceDoor) {
        if action.id == "pane.out" { return ViewTakeOut.take(page, levers: levers, appModel: appModel) }
        session.submit(levers.item, row: levers.item.row, action: action.id, value: nil, call: action.call, door: door)
    }
}

private struct TranscriptViewAway: View {
    let page: String
    let title: String
    let host: ViewHost
    let levers: [PartFace.Section]
    @Environment(AppModel.self) private var appModel
    @Environment(\.findMarks) private var found

    private var place: String {
        host == .card ? "in the card" : HUDController.shared.isOn ? "on the desktop" : ViewTakeOut.hasPlace(appModel) ? "in the Work pane" : "taken out"
    }

    var body: some View {
        Button { ViewTakeOut.putBack(page, levers: ViewLevers(levers), appModel: appModel) } label: {
            Text("\(Text(title, found: found, .heading)) \u{00B7} \(place)")
                .landsFound(found, .heading)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.quiet)
        }
        .buttonStyle(.plain)
        .help("Bring it back here")
        .accessibilityHint("Brings it back into the conversation")
    }
}
