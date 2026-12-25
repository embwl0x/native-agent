import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeView.swift` | `MadeView`: a view that is a piece in Make, live where Make opens it: the page the body stands it on, kept on screen while its next version is read, each control saved through that page's own door, its asks and links working as a page's do, and what keeps it from drawing told to whoever opened it; and its small picture, its rows as they stand |

struct MadeView: View {
    private struct Told: Equatable {
        let version: String
        let ready: Bool
        let issue: String?
    }

    private struct ActivityTarget: Identifiable {
        let reference: WorkOverviewReference
        var id: String { reference.kind.rawValue + ":" + reference.id }
    }

    let version: String
    let page: String?
    var report: @MainActor (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var appModel
    @State private var session = FacePageSession()
    @State private var stood: String?
    @State private var issue: String?
    @State private var followed: String?
    @State private var activityTarget: ActivityTarget?

    var body: some View {
        let on = page ?? stood
        let snapshot = on.flatMap { appModel.face.slot(.page($0)).value(as: PartFaceSnapshot.self) }
        let face = snapshot?.drawnFace
        let unable = face == nil ? issue ?? snapshot?.error?.message : nil
        ScrollView {
            if let on, let face {
                FaceView(face: face.bare(line: face.line), door: door(on), session: session, leaf: { FacePageView.leaf($0) })
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else if unable == nil { ShellLoadingState(text: "Opening it…") }
        }
        .scrollPosition(id: Binding(get: { session.scrollAnchor }, set: { session.scrollAnchor = $0 }), anchor: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .modifier(FaceObservation(demand: on.map { .key(.page($0)) }, reported: $issue))
        .safeAreaInset(edge: .bottom) {
            if let followed { FaceObservationIssue(text: followed) }
            else if face != nil, let issue { FaceObservationIssue(text: issue) }
        }
        .pageSheet(item: $activityTarget) { target in
            MacWorkOverviewDetail(reference: target.reference) { activityTarget = nil }
        }
        .onChange(of: page, initial: true) { _, now in
            guard let now else { return }
            stood = now
            session.tells(door(now))
        }
        .onChange(of: face.map { FacePageSession.Presented(version: snapshot?.version, revision: snapshot?.pageRevision, face: $0) }, initial: true) { _, now in
            session.presented = now
        }
        .onChange(of: Told(version: version, ready: page != nil && face != nil, issue: unable), initial: true) { _, now in
            if now.ready { report(nil) } else if let issue = now.issue { report(issue) }
        }
        .onDisappear { session.presented = nil }
        .accessibilityIdentifier("make.view")
    }

    private func door(_ page: String) -> ClosureFaceDoor { appModel.pageDoor(page: page, open: open) }

    private func open(_ link: String) {
        followed = nil
        Task {
            do { _ = try await MacFaceLinks.follow(link, appModel: appModel) { activityTarget = ActivityTarget(reference: $0) } }
            catch { followed = error.localizedDescription }
        }
    }
}

struct MadeViewPicture: View {
    let document: BoardDocument

    var body: some View {
        let rows = Array(document.elements.lazy.filter { $0.type != "setting" && ($0.string("title") ?? $0.string("text")) != nil }.prefix(8))
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            Text(document.view?["title"]?.stringValue ?? "").fontWeight(.semibold).lineLimit(2)
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: NativeAgentSpacing.md) {
                    Text(rows[row].string("title") ?? rows[row].string("text") ?? "").lineLimit(1)
                    Spacer(minLength: 0)
                    if let value = rows[row].string("value") ?? rows[row].number("value").map({ $0.formatted() }) { Text(value).lineLimit(1).monospacedDigit().foregroundStyle(ShellInk.quiet) }
                }
            }
        }
        .font(.system(size: 19))
        .foregroundStyle(NativeAgentShell.text)
        .padding(NativeAgentSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TodayPalette.sheetFill)
    }
}
