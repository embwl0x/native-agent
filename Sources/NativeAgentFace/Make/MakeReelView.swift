import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `MakeReelView.swift` | A film of places where it stands open: `PageMakeReel` reads one version and its takes, keeps the film that stands until the next is there, and says why one can't be read; `MakeReelView` plays it whole on the stage every film has, its places and sounds in one strip under it (`ReelStrip`), each change by hand going through `MakeEdits` as one version, the film taking the change at once; the place pressed is what "Ask about this" points at |

extension Reel: MakePiece {
    static var noun: String { "film" }
    static var spotChanged: String { "The words of a place changed while you wrote, so yours were not saved." }
    var text: String { document.text }
    func place(_ spot: BoardSpot) -> BoardSpot? { document.place(spot) }
    func holds(_ spot: BoardSpot, _ words: String) -> Bool { document.holds(spot, words) }
    func nearest(_ spot: BoardSpot) -> (spot: BoardSpot, words: String, name: String?)? { document.nearest(spot) }
    static func opened(_ spot: BoardSpot) -> String? { BoardDocument.opened(spot) }
    mutating func write(_ spot: BoardSpot, _ words: String) -> Bool { document.write(spot, words) }
}

struct PageMakeReel: View {
    let reference: String
    let version: String
    var holding: SpotHolding?
    var report: @MainActor (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietCaptureSession) private var capture
    @State private var arrival: MakeArrival<Reel>?
    @State private var takes: ReelTakes?
    @State private var openedRevision: String?
    @State private var failed: (version: String, words: String)?
    @State private var observed: String?
    @State private var tries = 0
    private var key: FaceKey { .makePreview(reference: reference, version: version) }
    private var preview: MakePreviewFace? { appModel.face.slot(key).value(as: MakePreviewFace.self) }
    private var issue: String? { failed?.version == version ? failed?.words : nil }
    private var shown: MakeArrival<Reel>? {
        guard arrival?.version != version, let latest = MakePieces.reel(reference).latest, latest.version == version else { return arrival }
        return latest
    }
    private var told: MakeTold? {
        if takes != nil, shown?.version == version { return MakeTold(version: version, issue: nil) }
        return issue.map { MakeTold(version: version, issue: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if let issue {
                MakeUndrawn(words: issue) {
                    failed = nil
                    tries += 1
                }
            }
            if let observed { Text(observed).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            if let capture {
                if let preview, let image = capture.held(preview)?.image { Image(nsImage: image).resizable().scaledToFit() }
                else { MakeReadStatus(state: preview?.state, reading: "Reading the film…") }
            } else {
                let current = shown?.version == version
                if !current {
                    if let state = preview?.state, state != .ready { MakeReadStatus(state: state) }
                    else if issue == nil, observed == nil { ShellLoadingState(text: "Reading the film…") }
                }
                if let shown, let takes {
                    let ready = current && arrival?.version == version && openedRevision != nil && openedRevision == preview?.revision
                    MakeReelView(reference: reference, arrival: shown, takes: takes, holding: ready ? holding : nil).makeHeld(!current)
                }
            }
        }
        .task(id: MakeReading(preview: preview, asked: MakePieces.reel(reference).asked + tries)) {
            guard capture == nil, let preview, preview.state == .ready, preview.reference == reference, preview.version == version else { return }
            do {
                let opened = try await ReelTakes.opened(preview), read = try await opened.read()
                try Task.checkCancellation()
                takes = opened
                openedRevision = preview.revision
                arrival = MakeArrival(document: read, version: version)
                failed = nil
            } catch is CancellationError {
            } catch { failed = (version, "I couldn't read this film: " + error.localizedDescription) }
        }
        .onChange(of: told, initial: true) { _, now in if let now { report(now.issue) } }
        .modifier(FaceObservation(demand: .key(key), reported: $observed))
        .onDisappear { MakePieceWords.shared.said[reference] = nil }
    }
}

struct MakeReelView: View {
    private struct Film: Equatable {
        let reel: Reel
        let stamps: [String: String]
        let version: String
    }

    let reference: String
    let arrival: MakeArrival<Reel>
    let takes: ReelTakes
    var holding: SpotHolding?
    @Environment(AppModel.self) private var appModel
    @Environment(\.faceDrawing) private var drawing
    @State private var play = ReelPlay()
    @State private var chosen: String?

    var body: some View {
        let edits = MakePieces.reel(reference), older = edits.read > MakePieces.number(arrival.version)
        let changeable = !older && edits.latest != nil, reel = changeable ? edits.drawn(over: arrival) : arrival.document
        let versions = appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.versions ?? [], appModel = self.appModel
        let version = versions.last { $0.reference == reference && $0.version == arrival.version }
            ?? FaceMakeVersion(reference: reference, version: arrival.version, title: reel.title ?? "Film", date: nil, kind: Reel.type, type: Reel.type)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            MakeEditsNotice(edits: edits, shown: reel) { held, now in
                edits.write(now, held.words, for: held.id, seen: edits.newer, appModel: appModel)
            }
            if older {
                Text("This is version \(arrival.version). Changes by hand go on the newest, version \(edits.read).")
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
            if let issue = play.issue { Text(issue).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled) }
            let drawn = play.shows(arrival, takes: takes)
            MovieStage(url: takes.reel, plays: false, holding: drawn ? holding : nil, film: play.player, leaves: { await MadeHand.dragged(version, appModel) })
                .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
            ReelStrip(reel: reel, play: play, edits: edits, changeable: changeable,
                      titles: Dictionary(versions.map { ($0.reference, $0.title) }) { _, last in last }, chosen: $chosen)
            if edits.isSaving { Text("Saving…").font(ShellType.label).foregroundStyle(ShellInk.quiet) }
        }
        .task(id: Film(reel: reel, stamps: takes.stamps, version: arrival.version)) {
            let mark = reel == arrival.document ? holding?.spot?.at : nil
            await play.show(reel, takes, version: arrival.version, from: mark)
        }
        .onChange(of: drawing.shown && play.film != nil, initial: true) { _, now in play.listen(now) }
        .onChange(of: arrival, initial: true) { _, now in edits.arrive(now, appModel: appModel) }
        .onChange(of: pointed(in: reel), initial: true) { _, now in edits.pointed = now }
        .onDisappear {
            edits.pointed = nil
            play.end()
        }
    }

    private func pointed(in reel: Reel) -> MakePointed? {
        guard let place = reel.places.first(where: { $0.id == chosen }) else { return nil }
        let words = PartFace.oneLine(place.words, limit: 400), called = "The place at " + Reel.clock(place.at)
        return MakePointed(place: called, words: called + " (\(place.id)) in the film" + (words.isEmpty ? "" : ", which reads: " + words))
    }
}
