import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `MadePiece.swift` | `MadePiece`: one made piece open in its room: its picture flying from its tile, or from the chat, to its place, then the one picture viewer, or the piece's own editor, live view or preview; a table, a board, a film of places or a view keeps its place from version to version; the arrow keys through the wall's order and through its versions; what stands, with its title, its actions and what was asked for, stays until the version asked for is really there, and is let go at once when that one's file cannot be read; a table or board stands once it is read, for that very version; a version whose page did not load says so with the cause and Try again, never counts as there and never takes the place of the one that stands; a piece shows its newest version, a new one taking its place as it lands, until the user picks another, which then stays, and one made again from it is turned to when it lands; a version that is gone, or whose file is, said so with the newest offered; what was said to have changed in it under it; any two versions held over each other with a divider (`MadeCompare`); an area held on a picture or a movie taken as what the next words are about, its edge breathing while that change is made (`AppModel.change`); the version the user asked for turned to as it lands, before its turn is over or after, whatever version they had picked, at the same zoom, with each spot on its own cut, its edge held until then and let go with it, or when the change fails; the version before shown while a picture is pressed and held; a try that was never shown opened the same way and never the newest; the spot something was said of drawn while its words are read (`MadeTold`); what stands now, including the revision of a drawn picture, told to its host (`MadeSeen`) |

struct MadePiece: View {
    private struct Shown: Equatable {
        let version: FaceMakeVersion
        let preview: MakePreviewFace?

        var id: String {
            if stays { return version.reference }
            return version.isPicture ? version.handle : version.handle + " " + (preview?.revision ?? "")
        }
        var mark: String { stays ? version.handle : id }
        var stays: Bool { version.changesByHand || version.isView }
    }

    let reference: String
    let stage: MadeStage
    let standing: Bool
    let top: CGFloat
    @Environment(AppModel.self) private var appModel
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.quietCaptureSession) private var capture
    @State private var area = CGRect.zero
    @State private var stood: Shown?
    @State private var pressed: Shown?
    @State private var covered = false
    @State private var seen: (reference: String, version: String)?
    @State private var again: String?
    @State private var landed: String?
    @State private var coming: String?
    @State private var undrawn: (id: String, words: String)?
    @State private var tries: [String: Int] = [:]
    @State private var asked = false
    @State private var against: String?
    @State private var observed: String?
    @State private var shelfIssue: String?
    @FocusState private var focused: Bool

    private func resolve(_ versions: [FaceMakeVersion], _ all: [FaceMakeVersion]) -> (version: FaceMakeVersion?, gone: Bool) {
        if let chosen = WorkPaneState.shared.selectedMakeVersions[reference] {
            let version = all.first { $0.version == chosen }
            return (version, version == nil)
        }
        if let seen, seen.reference == reference, let last = versions.last, !all.contains(where: { $0.version == seen.version }),
           MakePieces.number(seen.version) > MakePieces.number(last.version) { return (nil, true) }
        return (versions.last, false)
    }

    private struct Open {
        let shelf: MakeShelfFace?
        let pieces: [FaceMakeVersion]
        let versions: [FaceMakeVersion]
        let all: [FaceMakeVersion]
        let tries: Set<String>
        let asked: Shown?
        let on: Shown?
        let ready: Bool
        let failure: String?
        let undrawn: String?
        let gone: Bool
        var place: Int?
        var title: String { (on?.version ?? versions.last)?.title ?? "" }
        var demand: FaceDemand? { asked.map { .key(.makePreview(reference: $0.version.reference, version: $0.version.version)) } }
        var noFile: String? { if case .unavailable(let failure)? = asked?.preview?.state { failure.localizedDescription } else { nil } }
    }

    private func read() -> Open {
        let shelf = appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self), pieces = shelf?.pieces ?? []
        let versions = shelf?.versions.filter { $0.reference == reference } ?? []
        let tries = shelf?.tries?.filter { $0.reference == reference } ?? []
        let all = tries.isEmpty ? versions : (versions + tries).sorted { MakePieces.number($0.version) < MakePieces.number($1.version) }
        let (version, gone) = resolve(versions, all)
        let asked = pressed ?? version.map { version in
            Shown(version: version, preview: appModel.face.slot(.makePreview(reference: reference, version: version.version)).value(as: MakePreviewFace.self))
        }
        let trouble = asked.flatMap { failure(of: $0) }, issue = undrawn.flatMap { $0.id == asked?.mark ? $0.words : nil }
        let ready = trouble == nil && issue == nil && asked.map { isReady($0) } == true
        let told = trouble != nil || issue != nil && asked?.stays == true
        let before = stood.flatMap { stood in
            failure(of: stood) == nil && all.contains { $0.handle == stood.version.handle } ? stood : nil
        }
        return Open(shelf: shelf, pieces: pieces, versions: versions, all: all, tries: Set(tries.map(\.version)), asked: asked, on: asked == nil || ready || told ? asked : before ?? asked,
                    ready: ready, failure: trouble, undrawn: issue, gone: gone,
                    place: pieces.firstIndex { $0.reference == reference })
    }

    private func failure(of shown: Shown) -> String? {
        if case .unavailable(let failure)? = shown.preview?.state { return failure.localizedDescription }
        guard shown.version.isPicture, let preview = shown.preview, preview.state == .ready else { return nil }
        switch MadePictures.revision(of: preview) {
        case .failure(let issue): return issue.localizedDescription
        case .success(let revision):
            let picture = MadePictures.of(shown.version.handle)
            return picture.announced == revision ? picture.gone : nil
        }
    }

    private func isReady(_ shown: Shown) -> Bool {
        if standing { return true }
        if shown.version.isPicture {
            guard let preview = shown.preview, preview.state == .ready, let revision = preview.revision else { return false }
            return MadePictures.of(shown.version.handle).ready(for: revision)
        }
        return stood?.mark == shown.mark
    }

    private func picture(of version: FaceMakeVersion) -> NSImage? { MadePictures.of(version.handle).image(dark: colorScheme == .dark) }

    var body: some View {
        let open = read(), settled = standing || stage.settled, change = appModel.change(of: reference)
        followed(open, change)
            .preference(key: MadeSeen.self, value: sight(open))
            .onChange(of: open.asked?.version.handle, initial: true) { _, _ in
                (again, landed) = (nil, nil)
                if let version = open.asked?.version { seen = (version.reference, version.version) }
            }
            .onChange(of: open.asked?.preview, initial: true) { _, now in if capture == nil { MadePictures.hear(now) } }
            .onChange(of: settled && open.ready ? open.asked : nil, initial: true) { _, now in
                guard let now else { return }
                stood = now
                arrived(now, change)
            }
            .onChange(of: settled) { _, now in if !now { (stood, covered) = (nil, false) } }
            .onChange(of: open.failure) { _, now in
                guard now != nil else { return }
                stood = nil
                arrived(open.asked, change)
            }
            .task(id: open.asked?.version.handle) { await show(open.asked?.version) }
            .modifier(FaceObservation(demand: .key(.makeShelf), reported: $shelfIssue))
            .modifier(FaceObservation(demand: open.demand, reported: $observed))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(open.title.isEmpty ? "A piece I made" : open.title)
    }

    private func followed(_ open: Open, _ change: AskBarSent?) -> some View {
        let earlier = standing ? nil : before(open), landing = open.asked.map { MadeStage.Landing(reference: reference, place: fitted($0.version)) }
        return keyed(open)
            .onChange(of: open.versions.last?.handle) { was, now in
                follow(landed, among: open.versions)
                guard let change, change.isDue(after: was), was?.hasPrefix(reference + "/") == true, let now else { return }
                coming = now
                showLatest()
            }
            .onChange(of: change) { was, now in
                guard let was, was.spot != now?.spot else { return }
                let sent = appModel.askBar[SentMessage.piecePlace(reference)]
                if sent?.message != was.message || sent?.refused == false { letGo(was) }
            }
            .onChange(of: open.asked == nil && open.shelf?.state == .ready && open.shelf?.incomplete?[reference] == nil, initial: true) { _, missing in
                if missing, !standing { stage.left() }
            }
            .onChange(of: landing, initial: true) { _, now in stage.landing = now }
            .task(id: earlier?.handle) { await show(earlier) }
    }

    private func show(_ version: FaceMakeVersion?) async {
        guard capture == nil, let version, version.isPicture else { return }
        await MadePictures.of(version.handle).show(MadePictures.size(version, side: MadePictures.whole, dark: false),
                                                   MadePictures.read(version, client: appModel.client))
    }

    private func sight(_ open: Open) -> MadeSeen {
        let state: MadeSight.State, cause: String?, pick = WorkPaneState.shared.selectedMakeVersions[reference]
        let unread = open.shelf?.incomplete?[reference]?.localizedDescription
        if standing { (state, cause) = (.drawing, nil) }
        else if open.asked == nil {
            if let unread { (state, cause) = (.failed, unread) }
            else if open.gone, !open.versions.isEmpty { (state, cause) = (.gone, nil) }
            else if case .unavailable(let failure)? = open.shelf?.state { (state, cause) = (.failed, failure.localizedDescription) }
            else { (state, cause) = (open.shelf?.state == .ready ? .missing : shelfIssue == nil ? .drawing : .failed, shelfIssue) }
        } else if let failure = open.failure ?? open.undrawn ?? observed ?? unread { (state, cause) = (.failed, failure) }
        else { (state, cause) = (stage.settled && open.ready ? .shown : .drawing, nil) }
        let sight = MadeSight(reference: reference, pick: pick, version: open.asked?.version.version,
                              newest: open.versions.last?.version, state: state, cause: cause)
        return MadeSeen(sight: sight, picture: open.asked?.version.isPicture == true ? open.asked?.preview?.revision : nil)
    }

    private func keyed(_ open: Open) -> some View {
        layout(open)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { step(-1, from: open.place, in: open.pieces) }
            .onKeyPress(.rightArrow) { step(1, from: open.place, in: open.pieces) }
            .onKeyPress(.upArrow) { turn(1, from: open.asked?.version, in: open) }
            .onKeyPress(.downArrow) { turn(-1, from: open.asked?.version, in: open) }
            .onChange(of: stage.takesKeys, initial: true) { _, takes in if takes, !standing { focused = true } }
    }

    private func layout(_ open: Open) -> some View {
        let versions = open.versions, grown = standing || stage.grown, settled = standing || stage.settled
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                header(open)
                said(open)
                stand(open, settled: settled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MadeStage.room)) } action: { now in
                        area = now
                        if now.width > 0, now.height > 0 { stage.laidOut() }
                    }
                if open.all.count > 1 {
                    MadeVersions(versions: open.all, tries: open.tries, chosen: open.asked?.version.version) { choose($0, among: versions) } press: { version in
                        choose(version, among: versions)
                        point(at: version.said?.last { $0.spot != nil }, on: version)
                    }
                        .padding(.horizontal, WorkPane.inset.leading)
                }
                if let version = open.on?.version {
                    if let changed = version.changed {
                        Text(changed).font(ShellType.label).foregroundStyle(ShellInk.quiet).lineLimit(3).textSelection(.enabled)
                            .padding(.horizontal, WorkPane.inset.leading)
                    }
                    MadeActs(version: version, noFile: open.noFile) { hear($0, of: version, among: open.versions) }
                        .id(version.handle).padding(.horizontal, WorkPane.inset.leading)
                    if version.said != nil || version.madeBy != nil || open.tries.contains(version.version) {
                        MadeTold(version: version, isTry: open.tries.contains(version.version)) { point(at: $0, on: version) }
                            .id(version.handle).padding(.horizontal, WorkPane.inset.leading)
                    }
                    if version.prompt != nil { words(version).padding(.horizontal, WorkPane.inset.leading) }
                }
            }
            .padding(.top, top + WorkPane.inset.top)
            .padding(.bottom, WorkPane.inset.bottom)
            .opacity(grown ? 1 : 0)
            if let on = open.on, !standing, open.failure == nil {
                flying(on.version, picture(of: on.version) ?? stage.small ?? versions.last.flatMap { picture(of: $0) }, grown: grown,
                       hidden: settled && (compared(open) != nil || open.undrawn != nil && on.id == open.asked?.id || (on.version.isPicture ? covered : stood?.id == on.id)))
            }
        }
    }

    private func others(_ open: Open) -> [FaceMakeVersion] {
        guard let on = open.on?.version, MadeCompare.holds(on) else { return [] }
        return open.all.filter { $0.version != on.version && MadeCompare.holds($0) }
    }

    private func compared(_ open: Open) -> FaceMakeVersion? { against.flatMap { chosen in others(open).first { $0.version == chosen } } }

    private func first(among others: [FaceMakeVersion], beside on: FaceMakeVersion?) -> FaceMakeVersion? {
        others.last { MakePieces.number($0.version) < MakePieces.number(on?.version ?? "") } ?? others.first
    }

    @ViewBuilder private func comparing(_ open: Open) -> some View {
        let others = others(open)
        if let held = compared(open) {
            Menu("Over version " + held.version) {
                ForEach(others, id: \.version) { version in
                    Button("Version " + version.version) { against = version.version }
                }
            }
            .menuStyle(.button).buttonStyle(.shellPlain).fixedSize()
            Button("Done") { against = nil }.buttonStyle(.shellPlain)
        } else if open.ready, let other = first(among: others, beside: open.on?.version) {
            Button("Compare") { against = other.version }.buttonStyle(.shellPlain).help("Hold two versions over each other")
        }
    }

    private func header(_ open: Open) -> some View {
        let title = open.title, place = open.place, pieces = open.pieces
        return HStack(spacing: NativeAgentSpacing.sm) {
            Button("Back") { stage.back() }.buttonStyle(.shellPlain)
            Text(title).font(ShellType.labelMedium).lineLimit(1).truncationMode(.tail).textSelection(.enabled)
            Spacer(minLength: 0)
            if !standing { comparing(open) }
            if let place, pieces.count > 1 {
                PictureSteps(place: place, count: pieces.count) { _ = step($0, from: place, in: pieces) }
            }
        }
        .font(ShellType.label)
        .padding(.horizontal, WorkPane.inset.leading)
    }

    @ViewBuilder private func said(_ open: Open) -> some View {
        let shelf = open.shelf
        Group {
            if open.asked == nil {
                if open.gone, !open.versions.isEmpty { said("That version is gone.", in: ShellInk.quiet, latest: true) }
                else if let missing = shelf?.incomplete?[reference] { FaceReadStatus(state: .unavailable(missing)) }
                else if shelf?.state == .ready {
                    Text("This piece isn't on my Make shelf any more.").font(ShellType.label).foregroundStyle(ShellInk.quiet)
                } else { MakeReadStatus(state: shelf?.state, reading: "Reading what I've made…", observed: shelfIssue) }
            } else if let observed {
                MakeReadStatus(state: nil, observed: observed)
            } else if let failure = open.failure {
                said(failure, in: NativeAgentShell.trouble, latest: open.asked?.version.handle != open.versions.last?.handle)
            } else if let undrawn = open.undrawn, let asked = open.asked, asked.id != open.on?.id {
                HStack(spacing: NativeAgentSpacing.sm) {
                    Text("Version \(asked.version.version) isn't on screen. " + undrawn).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                    Button("Try again") { tryAgain(asked) }.buttonStyle(.shellPlain)
                }
                .font(ShellType.label)
            }
        }
        .padding(.horizontal, WorkPane.inset.leading)
    }

    private func said(_ words: String, in ink: some ShapeStyle, latest: Bool) -> some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Text(words).foregroundStyle(ink).textSelection(.enabled)
            if latest { Button("Show the latest", action: showLatest).buttonStyle(.shellPlain) }
        }
        .font(ShellType.label)
    }

    private func showLatest() {
        WorkPaneState.shared.madeOrigin = nil
        seen = nil
        if WorkPaneState.shared.selectedMakeVersions[reference] != nil { WorkPaneState.shared.selectedMakeVersions[reference] = nil }
    }

    private func tryAgain(_ shown: Shown) {
        undrawn = nil
        tries[shown.id, default: 0] += 1
    }

    private func drawn(_ shown: Shown, _ issue: String?) {
        if let issue {
            undrawn = (shown.mark, issue)
            if stood?.mark == shown.mark { stood = nil }
            return
        }
        if undrawn?.id == shown.mark { undrawn = nil }
        withAnimation(shown.stays ? nil : NativeAgentMotion.crossfade) { stood = shown }
    }

    private func hear(_ now: MadeActs.Again, of version: FaceMakeVersion, among versions: [FaceMakeVersion]) {
        switch now {
        case .began: again = version.handle
        case .ended: if again == version.handle { again = nil }
        case .landed(let made):
            guard again == version.handle else { return }
            again = nil
            landed = made
            follow(made, among: appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.versions.filter { $0.reference == reference } ?? versions)
        }
    }

    private func follow(_ made: String?, among versions: [FaceMakeVersion]) {
        guard let made, let version = versions.first(where: { $0.version == made }) else { return }
        landed = nil
        choose(version, among: versions)
    }

    private func stand(_ open: Open, settled: Bool) -> some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { stage.back() }
            if settled, open.failure == nil, let on = open.on, let held = compared(open) {
                MadeCompare(before: held, now: on.version).padding(.horizontal, WorkPane.inset.leading)
            } else if settled, open.failure == nil, let on = open.on {
                if on.version.isPicture, capture == nil, let image = picture(of: on.version) {
                    let version = on.version, appModel = self.appModel
                    PictureStage(image: image, thing: reference, name: version.title, before: before(open).flatMap { picture(of: $0) },
                                 file: { await MadeHand.dragged(version, appModel) },
                                 beside: { stage.back() }, touched: { focused = true }, stands: { if $0 { covered = true } }, holding: holding(on))
                        .padding(.horizontal, WorkPane.inset.leading)
                }
                ForEach(opened(on, open.asked), id: \.id) { shown in
                    preview(shown)
                        .opacity(shown.id == on.id ? 1 : 0)
                        .allowsHitTesting(shown.id == on.id)
                        .accessibilityHidden(shown.id != on.id)
                        .transition(NativeAgentMotion.fade)
                }
            }
        }
    }

    private func before(_ open: Open) -> FaceMakeVersion? {
        guard let on = open.on?.version, on.isPicture else { return nil }
        return open.versions.last { $0.isPicture && MakePieces.number($0.version) < MakePieces.number(on.version) }
    }

    private func arrived(_ shown: Shown?, _ change: AskBarSent?) {
        guard let coming, shown?.version.handle == coming else { return }
        self.coming = nil
        letGo(change)
    }

    private func letGo(_ change: AskBarSent?) {
        guard let handle = change?.markedVersion, let spot = change?.spot else { return }
        let key = WorkPaneState.Mark.piece(handle, spot.rendition)
        if WorkPaneState.shared.spots[key] == spot { WorkPaneState.shared.spots[key] = nil }
    }

    private func holding(_ display: Shown) -> SpotHolding {
        let version = display.version, work = WorkPaneState.shared
        let rendition = display.preview?.revision.map { version.isReel ? InHand.Rendition.reel($0) : .file($0) }
        let key = WorkPaneState.Mark.piece(version.handle, rendition)
        let spot = work.spots[key], change = appModel.change(of: version.reference)
        let making = drawing.shown && spot != nil && change?.markedVersion == version.handle && change?.spot == spot && change?.end == nil
        let source = work.madeOrigin.flatMap { origin in
            origin.made?.ref == version.reference && origin.made?.version == Int(version.version) ? origin : nil
        }
        return SpotHolding(spot: spot, making: making, pressing: { pressed = $0 ? display : nil }) { now in
            var mark = now
            mark?.rendition = rendition
            if work.spots[key] != mark { work.spots[key] = mark }
            guard let mark else { return }
            appModel.bringTyping(with: (source ?? InHand.made(version)).pointing(at: mark))
        }
    }

    private func opened(_ on: Shown, _ asked: Shown?) -> [Shown] {
        let next = asked ?? on
        return (next.id == on.id ? [next] : [on, next]).filter { shown in
            shown.stays || shown.preview?.state == .ready && (capture != nil || !shown.version.isPicture)
        }
    }

    @ViewBuilder private func preview(_ shown: Shown) -> some View {
        let version = shown.version
        if version.kind == BoardDocument.type {
            PageMakeBoard(reference: version.reference, version: version.version, report: { drawn(shown, $0) })
                .environment(\.boardFillsWindow, true)
                .padding(.horizontal, WorkPane.inset.leading)
        } else if version.isView {
            MadeView(version: version.version, page: shown.preview?.page, report: { drawn(shown, $0) })
                .id(tries[shown.version.reference] ?? 0)
                .padding(.horizontal, WorkPane.inset.leading)
        } else if version.isReel {
            PageMakeReel(reference: version.reference, version: version.version, holding: holding(shown), report: { drawn(shown, $0) })
                .padding(.horizontal, WorkPane.inset.leading)
        } else if version.changesByHand {
            PageMakeSheet(reference: version.reference, version: version.version, report: { drawn(shown, $0) })
                .environment(\.boardFillsWindow, true)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, WorkPane.inset.leading)
        } else if let preview = shown.preview {
            GrantedMakePreview(preview: preview, holding: holding(shown), report: { drawn(shown, $0) })
                .id(tries[shown.id] ?? 0)
                .padding(.horizontal, WorkPane.inset.leading)
        }
    }

    private func flying(_ version: FaceMakeVersion, _ image: NSImage?, grown: Bool, hidden: Bool) -> some View {
        let home = stage.flies ? stage.home : nil
        let rect = grown ? fitted(version) : home ?? fitted(version)
        let shape = RoundedRectangle(cornerRadius: grown || home == nil ? ShellRadius.card : ShellRadius.inline, style: .continuous)
        return ZStack {
            Rectangle().fill(NativeAgentShell.quietFill).opacity(image == nil ? 1 : 0)
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: rect.width, height: rect.height, alignment: .top)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .clipShape(shape)
        .scaleEffect(grown || home != nil || NativeAgentMotion.reducesMotion ? 1 : NativeAgentMotion.arrivalScale)
        .opacity(grown || home != nil ? 1 : 0)
        .opacity(stage.flight == nil ? 1 : 0)
        .animation(version.isPicture ? nil : NativeAgentMotion.crossfade) { $0.opacity(hidden ? 0 : 1) }
        .offset(x: rect.minX, y: rect.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func fitted(_ version: FaceMakeVersion) -> CGRect {
        let room = area.insetBy(dx: WorkPane.inset.leading, dy: 0)
        guard room.width > 0, room.height > 0 else { return area }
        let shape = version.shape, scale = min(room.width / shape.width, room.height / shape.height)
        let size = CGSize(width: shape.width * scale, height: shape.height * scale)
        return CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func words(_ version: FaceMakeVersion) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            FaceFoldRow(title: "What was asked for", open: asked) { asked.toggle() }
            if asked {
                let prompt = version.prompt ?? "", from = version.sources.map { "Made from " + $0.formatted(.list(type: .and)) + "." }
                ScrollView {
                    Text(prompt).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
                .transition(NativeAgentMotion.reveal())
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.md) {
                    Button("Copy the words") { copyWords(prompt) }.buttonStyle(.shellPlain)
                    if from != nil || version.settings != nil {
                        Text([from, version.settings].compactMap { $0 }.joined(separator: " ")).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
                    }
                }
                .font(ShellType.label)
            }
        }
    }

    private func copyWords(_ words: String) {
        if MacClipboard.copy(words) { appModel.systemToasts.push(SystemToast(kind: .success, text: "Copied what was asked for.")) }
        else { appModel.systemToasts.push(error: MacClipboard.copyFailure) }
    }

    private func step(_ by: Int, from place: Int?, in pieces: [FaceMakeVersion]) -> KeyPress.Result {
        guard let place, pieces.count > 1 else { return .ignored }
        if pieces.indices.contains(place + by) { stage.step(to: pieces[place + by].reference) }
        return .handled
    }

    private func turn(_ by: Int, from version: FaceMakeVersion?, in open: Open) -> KeyPress.Result {
        guard open.all.count > 1, let place = open.all.firstIndex(where: { $0.version == version?.version }) else { return .ignored }
        if open.all.indices.contains(place + by) { choose(open.all[place + by], among: open.versions) }
        return .handled
    }

    private func point(at said: FaceMakeVersion.Said?, on version: FaceMakeVersion) {
        guard let said, let spot = said.spot else { return }
        guard let session = said.conversation else {
            appModel.systemToasts.push(error: "I can’t find that question in our chat.")
            return
        }
        var question = InHand(.message, line: version.title, message: said.message, session: session)
        question.spot = spot
        ThingOpening.returnTo(question, session: appModel.activeChatSessionId, appModel)
    }

    private func choose(_ version: FaceMakeVersion, among versions: [FaceMakeVersion]) {
        WorkPaneState.shared.madeOrigin = nil
        let chosen = version.version == versions.last?.version ? nil : version.version
        if WorkPaneState.shared.selectedMakeVersions[reference] != chosen { WorkPaneState.shared.selectedMakeVersions[reference] = chosen }
    }
}
