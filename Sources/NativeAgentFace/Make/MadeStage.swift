import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeStage.swift` | `MadeStage` and `MadeRoom`: how a made piece stands in the room it was opened in (the Work pane, a page): it grows out of the tile it was pressed on by one spring, what was there staying behind it unmoved, and goes back into its tile, wherever that hangs by then, by Back, Escape or a press beside it; opened from elsewhere it comes as the small picture pressed there (`MadeFlight`), or arrives with no tile, and still goes home to one when it hangs there; Reduce Motion crosses over instead; the wall over a page is opened the same way |

@MainActor @Observable
final class MadeStage: FaceEscapeHolder {
    nonisolated static let room = "made-room"

    private(set) var piece: String?
    private(set) var grown = false
    private(set) var settled = false
    private(set) var home: CGRect?
    private(set) var takesKeys = false
    private(set) var flight: MadeFlight?
    private(set) var small: NSImage?
    var wallOpen = false
    @ObservationIgnored var choose: (String?) -> Void = { _ in }
    @ObservationIgnored var hangs: [Hanging: (String, Bool) -> CGRect?] = [:]
    let perch = MadePerch()
    @ObservationIgnored var landing: Landing? { didSet { takeOff() } }
    @ObservationIgnored private var wanted: String?
    @ObservationIgnored private var arriving = false

    enum Hanging { case wall, strip }

    struct Landing: Equatable {
        let reference: String
        let place: CGRect
    }

    var flies: Bool { home != nil && !NativeAgentMotion.reducesMotion }

    func press(_ reference: String, version: String? = nil) {
        if WorkPaneState.shared.selectedMakeVersions[reference] != version { WorkPaneState.shared.selectedMakeVersions[reference] = version }
        step(to: reference)
    }

    func step(to reference: String) {
        WorkPaneState.shared.madeOrigin = nil
        takesKeys = true
        MadeFlight.waiting = nil
        choose(reference)
    }

    func start(on reference: String?) {
        wanted = reference
        (piece, grown, settled) = (reference, reference != nil, reference != nil)
    }

    func follow(_ reference: String?) {
        guard wanted != reference else { return }
        wanted = reference
        flight?.end()
        flight = reference.flatMap { MadeFlight.taken(to: $0) }
        if reference != nil { small = flight?.image }
        if let reference {
            if piece == nil {
                home = takesKeys && flight == nil ? place(reference, bring: false) : nil
                (arriving, settled) = (true, false)
                piece = reference
            } else {
                piece = reference
                home = nil
                if flight != nil { settled = false }
                if !arriving { arrive() }
            }
        } else if let leaving = piece {
            home = place(leaving, bring: true)
            (settled, arriving) = (false, false)
            withAnimation(curve) { grown = false } completion: { [self] in
                guard wanted == nil else { return }
                (piece, home, small, takesKeys) = (nil, nil, nil, false)
            }
        }
    }

    func left() {
        flight?.end()
        flight = nil
        if wanted != nil, grown { settled = true }
    }

    func hung() {
        guard wanted == nil, let piece, let now = place(piece, bring: false), now != home else { return }
        withAnimation(curve) { home = now }
    }

    func laidOut() {
        guard arriving else { return }
        arriving = false
        arrive()
    }

    private func arrive() {
        withAnimation(curve) { grown = true } completion: { [self] in
            if wanted != nil, grown, flight == nil { settled = true }
        }
        takeOff()
    }

    private func takeOff() {
        guard let flight, !flight.isUp, !arriving, let landing, landing.reference == piece, !landing.place.isEmpty else { return }
        flight.fly(to: { [weak self] in self.flatMap { stage in stage.landing.flatMap { stage.perch.onScreen($0.place) } } }) { [weak self] in
            guard let self, self.flight === flight else { return }
            (self.flight, settled) = (nil, true)
        }
    }

    private var curve: Animation { NativeAgentMotion.reducesMotion ? NativeAgentMotion.crossfade : NativeAgentMotion.springCurve }

    private func place(_ reference: String, bring: Bool) -> CGRect? {
        (wallOpen ? nil : hangs[.strip]?(reference, bring)) ?? hangs[.wall]?(reference, bring)
    }

    func back() {
        if wanted != nil { choose(nil) } else if piece == nil { showWall(false) }
    }

    func showWall(_ open: Bool) {
        guard wallOpen != open else { return }
        withAnimation(curve) { wallOpen = open }
    }

    func closes() -> Bool {
        guard wanted != nil || wallOpen && piece == nil else { return false }
        back()
        return true
    }
}

struct MadeRoom<Behind: View>: View {
    @Environment(AppModel.self) private var appModel
    let piece: String?
    var top: CGFloat = 0
    let choose: (String?) -> Void
    @ViewBuilder let behind: Behind
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var stage = MadeStage()
    @State private var begun = false

    var body: some View {
        let whole = quietOffscreenRead || !begun && !MadeFlight.comes(to: piece)
        let shown = whole ? piece : stage.piece
        let open = whole ? piece != nil : stage.grown
        let shelf = appModel.face.slot(.makeShelf).select("handles", as: MakeShelfFace.self) { $0?.state == .ready ? $0?.all.map(\.handle) : nil }
        ZStack(alignment: .topLeading) {
            behind
                .opacity(open ? 0 : 1)
                .allowsHitTesting(shown == nil)
                .accessibilityHidden(shown != nil)
            if let shown { MadePiece(reference: shown, stage: stage, standing: whole, top: top) }
        }
        .coordinateSpace(.named(MadeStage.room))
        .environment(stage)
        .background { if !quietOffscreenRead { MadePerchView(perch: stage.perch) } }
        .background {
            if !quietOffscreenRead, shown != nil || stage.wallOpen {
                FaceEscape(holder: stage) { !($0.firstResponder is NSTextView) }
            }
        }
        .onAppear {
            stage.choose = { [choose, appModel] chosen in
                if let chosen { MadeHand.tell("opened", chosen, version: WorkPaneState.shared.selectedMakeVersions[chosen], appModel) }
                choose(chosen)
            }
            if !begun {
                let comes = !quietOffscreenRead && MadeFlight.comes(to: piece)
                stage.start(on: comes ? nil : piece)
                begun = true
                if comes { stage.follow(piece) }
            }
        }
        .onDisappear { stage.left() }
        .onChange(of: piece) { _, now in stage.follow(now) }
        .onChange(of: shelf, initial: true) { _, now in if let now, !quietOffscreenRead { MadePictures.hear(now) } }
    }
}
