import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptSettingRows.swift` | The settings a turn changed, each as its own row in the chat: the row its page draws, found there by the setting it sets and pressed through that page's door, live while in sight, with what it was before in place of its detail and its words leading to it on its page; until that page is read, the page as it last stood or the change's own words at the same height; one its page does not draw reads as the change's line, with its Take back |

struct TranscriptSettingRows: View {
    let changes: [TranscriptChange]
    let inSight: Bool
    let takeBack: (TranscriptChange) -> Void

    private struct Place: Identifiable {
        let id: String
        let page: String?
        var changes: [TranscriptChange]
    }

    private var places: [Place] {
        changes.reduce(into: []) { places, change in
            let page = Self.page(of: change)
            if let index = places.firstIndex(where: { $0.page == page }) { places[index].changes.append(change) }
            else { places.append(Place(id: page ?? "", page: page, changes: [change])) }
        }
    }

    private static func page(of change: TranscriptChange) -> String? {
        guard let link = change.link, case .page(let named, item: _)? = FaceLink(link), let page = QuietPages.page(named: named),
              page.item != .chat else { return nil }
        return SidebarItem.doorPage(page.item) ?? page.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            ForEach(places) { place in
                if let page = place.page { TranscriptSettingPlace(page: page, changes: place.changes, inSight: inSight, takeBack: takeBack) }
                else { TranscriptSettingLines(changes: place.changes, takeBack: takeBack) }
            }
        }
        .frame(maxWidth: NativeAgentShellLayout.replyMaxWidth, alignment: .leading)
    }
}

private struct TranscriptSettingPlace: View {
    @State private var activityTarget: WorkDetailTarget?
    let page: String
    let changes: [TranscriptChange]
    let inSight: Bool
    let takeBack: (TranscriptChange) -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.faceStyle) private var style
    @Environment(\.findMarks) private var marks
    @State private var session = FacePageSession()
    @State private var issue: String?
    @State private var feedback: String?

    var body: some View {
        let snapshot = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)
        let face = snapshot == nil ? appModel.picture.page(page) : snapshot?.drawnFace
        let reads = face?.allRows.contains { $0.running == true } ?? (snapshot == nil)
        let found = changes.map { change in (change: change, row: change.setting.flatMap { face?.row(setting: $0) }) }
        let rows = found.compactMap { found in found.row.map { row($0, found.change, in: face) } ?? (reads ? waiting(found.change) : nil) }
        let gone = reads ? [] : found.filter { $0.row == nil }.map(\.change)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if !rows.isEmpty {
                FaceView(face: PartFace(sections: [.init(id: TranscriptChange.settingMark, style: .list, rows: rows)]),
                         door: appModel.pageDoor(page: page, open: open), session: session, reading: snapshot?.pageRevision)
                    .environment(\.facePageKit, !FaceFence.keepsMain(page: page, item: nil, approvals: false))
                    .environment(\.facePage, true)
                    .environment(\.faceStyle, slot)
                    .environment(\.findMarks, marks?.drawn(as: Dictionary(found.compactMap { found in
                        found.row.map { (found.change.setting ?? found.change.about, $0.id) }
                    }) { first, _ in first }))
                    .plateWords()
                    .onAppear { session.notice = { words in feedback = words } }
            }
            if !gone.isEmpty { TranscriptSettingLines(changes: gone, takeBack: takeBack) }
            if let issue { Text(issue).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled) }
            if let feedback { Text(feedback).font(ShellType.label).textSelection(.enabled) }
        }
        .modifier(FaceObservation(demand: inSight && chatStage.shown && !quietOffscreenRead ? .key(.page(page)) : nil, reported: $issue))
        .onChange(of: snapshot?.pageRevision) { appModel.picture.keepPage(page) }
        .workDetail($activityTarget)
    }

    private var slot: FaceStyle {
        var slot = style
        slot.minimumHeight = AliveMetrics.rowHeight + NativeAgentShellLayout.controlHeight
        return slot
    }

    private func row(_ drawn: PartFace.Row, _ change: TranscriptChange, in face: PartFace?) -> PartFace.Row {
        var row = drawn
        if face?.allRows.contains(where: { $0.group.contains { $0.id == drawn.id } }) == true { row.title = change.title }
        if let control = drawn.control {
            if let was = change.was { row.detail = "It was " + (control.options?.first { $0.id == was }?.label ?? was) + "." }
            else if change.setting == "trust.preset" { row.detail = [change.said, row.detail].compactMap { $0 }.joined(separator: " · ") }
            row.actions = nil
        }
        (row.rows, row.inline, row.expands) = (nil, nil, nil)
        row.read = nil
        row.open = drawn.open ?? "page:" + page + "/" + drawn.id
        return row
    }

    private func waiting(_ change: TranscriptChange) -> PartFace.Row {
        PartFace.Row(id: change.setting ?? change.about, title: change.title, detail: change.said)
    }

    private func open(_ link: String) {
        feedback = nil
        let touched = session.takeTouched()
        Task {
            do { try await MacFaceLinks.followOwn(link, appModel) { activityTarget = $0 } }
            catch { session.refuse(touched, error) }
        }
    }
}

private struct TranscriptSettingLines: View {
    @State private var activityTarget: WorkDetailTarget?
    let changes: [TranscriptChange]
    let takeBack: (TranscriptChange) -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        ForEach(changes, id: \.about) { change in
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
                Button { if let link = change.link { MacFaceLinks.open(link, appModel, card: $activityTarget) } } label: {
                    Text("\(Text(change.title).font(ShellType.labelMedium).foregroundStyle(ShellInk.text)) \u{00B7} \(change.said)")
                        .multilineTextAlignment(.leading)
                }
                if change.takesBack == true {
                    Text("\u{00B7}")
                    Button("Take back") { takeBack(change) }.font(ShellType.labelMedium).foregroundStyle(ShellInk.text)
                }
            }
            .buttonStyle(.plain)
            .font(ShellType.label)
            .foregroundStyle(ShellInk.quiet)
        }
        .workDetail($activityTarget)
    }
}
