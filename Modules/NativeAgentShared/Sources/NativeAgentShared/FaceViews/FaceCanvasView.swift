import SwiftUI
// Blueprint: | `FaceCanvasView.swift` | A canvas block drawn with SwiftUI Canvas, scaled down only to fit its width, never for its height, on its section's leading edge (one with a stretch line widened to the room it is given instead of sitting short of it), its texts with lines broken into the room they take: one `FaceCanvasScene` per version, matched to the marks on screen when it came, drawn in its runs one over another; a still run is drawn once for its version and look and not again by a glide, a hover or a drag elsewhere, a live run on a timeline that runs only while something in it glides or moves and the block is seen (its window shown and uncovered, its page shown, and the block scrolled into view), off the main thread, and the scene is split again once the glide is over, so what only glided is still; everything not about the name pointed at recedes when the drawing has that name; read in full in group order through FaceCanvasReading, drawn under Increase Contrast with its words whole and nothing fainter than a quarter, settled at once when Reduce Motion comes on mid-glide, touched through `FaceCanvasTouch` over the same scene when a mark means something, its images' stills held while it shows and handed to the painter as they load, fail or arrive, and the door's inks and quiet ink handed to the painter |

struct FaceCanvasView: View {
    let canvas: PartFace.Canvas
    var ask: ((PartFace.Call) -> Void)? = nil
    var asking = false
    var controls: FaceCanvasControls? = nil
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.facePageStage) private var pageStage
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    #if os(iOS)
    @Environment(\.drawingQuestion) private var drawingQuestion
    @Environment(\.drawingAttachment) private var drawingAttachment
    #endif
    private var pageShown: Bool { pageStage.shown }
    @State private var scene: FaceCanvasScene?
    @State private var gliding = false
    @State private var room: Double = 0
    @State private var windowShown = true
    @State private var inView = true
    @State private var hand = FaceCanvasHand()

    var body: some View {
        let scene = self.scene ?? FaceCanvasScene(laid(canvas), original: canvas)
        let seen = scene.seen
        let look = self.look(scene, FaceSourceStills.shared.states(seen))
        let watched = drawing.shown && windowShown && inView && pageShown
        let held = hand.standing.flatMap { scene.grips[$0.control] }
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Fit(width: CGFloat(scene.width), height: CGFloat(scene.height)) {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    ForEach(Array(scene.runs.enumerated()), id: \.offset) { index, run in
                        let glides = run.glides && gliding
                        FaceCanvasRun(scene: scene, index: index, look: look, standing: standing(over: run), glides: glides,
                                      ticks: watched && !reduceMotion && (glides || run.moves)) { if gliding { settle() } }
                            .equatable()
                    }
                }
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(Text(scene.spoken))
                .accessibilityAddTraits(.isImage)
                .accessibilityHidden(reads)
                .overlay {
                    if scene.touched {
                        FaceCanvasTouch(scene: scene, hand: hand, still: reduceMotion,
                                        stirs: watched && !reduceMotion && (gliding || scene.runs.contains(where: \.moves)), ask: ask, asking: asking, controls: controls)
                    }
                }
            }
            if reads, scene.readable {
                FaceCanvasReading(scene: scene)
            } else {
                #if os(iOS)
                if let name = attention?.canvasSelection, scene.names.contains(name) { FaceCanvasAsk(name: name) }
                #endif
            }
        }
        .environment(\.canvasQuestion, question(scene))
        #if os(macOS)
        .background(FaceWindowWatch(shown: $windowShown))
        #endif
        .onScrollVisibilityChange(threshold: 0.01) { inView = $0 }
        .onAppear {
            if self.scene == nil { self.scene = scene }
            FaceSourceStills.shared.hold(seen)
        }
        .onDisappear { FaceSourceStills.shared.release(seen) }
        .onChange(of: seen) { old, new in
            FaceSourceStills.shared.hold(new)
            FaceSourceStills.shared.release(old)
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { room = $0 }
        .onChange(of: canvas) { _, new in
            let now = Date()
            let next = reduceMotion ? FaceCanvasScene(laid(new), original: new)
                : FaceCanvasScene(laid(new), original: new, after: FaceCanvasScene.snapshot(scene.marks(at: now, hand.standing)), at: now)
            self.scene = next
            gliding = next.glides
        }
        .onChange(of: reduceMotion) { if reduceMotion { settle() } }
        .onChange(of: legibilityWeight) { settle() }
        .onChange(of: dynamicTypeSize) { settle() }
        .onChange(of: room) { old, new in
            if canvas.stretch != nil || canvas.containsItem(where: \.paragraph) || min(old, canvas.width) != min(new, canvas.width) { settle() }
        }
        .onChange(of: held) { hand.drawn($0, $1) }
        .onChange(of: held.flatMap { controls?.writes($0) } == true) { _, writing in if !writing { hand.answered(held, controls) } }
        .padding(style.insets)
        .accessibilityElement(children: .contain)
    }

    private func standing(over run: FaceCanvasScene.Run) -> FaceCanvasScene.Standing? {
        hand.standing.flatMap { held in run.nodes.contains { $0.controls.contains(held.control) } ? held : nil }
    }

    private func settle() {
        scene = FaceCanvasScene(laid(canvas), original: canvas)
        gliding = false
    }

    private func look(_ scene: FaceCanvasScene, _ stills: [String: FaceSourceStills.State]) -> FaceCanvasRun.Look {
        FaceCanvasRun.Look(still: reduceMotion, contrast: contrast == .increased, stills: stills, quiet: quiet, inks: style.inks,
                           name: attention?.name.flatMap { scene.names.contains($0) ? $0 : nil }, bold: legibilityWeight == .bold)
    }

    private func laid(_ given: PartFace.Canvas) -> PartFace.Canvas {
        let sized = FaceCanvasText.sized(given.widened(to: room), across: room)
        guard sized.containsItem(where: \.paragraph) else { return sized }
        return sized.flowed { FaceCanvasText.wrap($0).map { ($0.lines, $0.pitch) } }
    }

    private var reads: Bool { voiceOver || dynamicTypeSize.isAccessibilitySize }

    private func question(_ scene: FaceCanvasScene) -> FaceCanvasQuestion? {
        guard let attention, !scene.names.isEmpty else { return nil }
        let showing = attention.showing
        #if os(macOS)
        guard let place = attention.speaks?(), showing != nil || PageFaceKey.paneParts(place.page) == nil else { return nil }
        let held = place.hand.thing
        let attached = held?.kind == .view && held?.page == place.page && held?.point == nil && held?.drawingShowing == showing ? held?.words : nil
        return FaceCanvasQuestion(attached: attached) { name in
            guard self.scene?.names.contains(name) == true, attention.showing == showing,
                  let now = attention.speaks?(), now.hand === place.hand, now.page == place.page else { return }
            attention.attach(name, to: place)
        }
        #else
        guard let drawingQuestion else { return nil }
        return FaceCanvasQuestion(attached: drawingAttachment?.words) { name in
            guard self.scene?.names.contains(name) == true, attention.showing == showing else { return }
            attention.explore(name)
            drawingQuestion(name)
        }
        #endif
    }

    private struct Fit: Layout {
        let width: CGFloat
        let height: CGFloat

        private func drawn(within room: CGFloat?) -> CGSize {
            let across = room.flatMap { $0.isFinite ? $0 : nil } ?? width
            let scale = max(0, min(1, across / width))
            return CGSize(width: width * scale, height: height * scale)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = drawn(within: proposal.width)
            return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? size.width, height: size.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let size = drawn(within: bounds.width)
            subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(size))
        }
    }
}
