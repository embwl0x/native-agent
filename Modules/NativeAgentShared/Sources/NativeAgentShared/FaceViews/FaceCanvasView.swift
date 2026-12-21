import SwiftUI
// Blueprint: | `FaceCanvasView.swift` | A canvas block drawn with SwiftUI Canvas, scaled down only to fit its width, never for its height, on its section's leading edge (one with a stretch line widened to the room it is given instead of sitting short of it), its texts with lines broken into the room they take, gliding to each new packet (the whole scene redrawn each frame of the glide), then drawn in its scene's runs one over another: a still run drawn once for its scene, size and look, a moving run redrawn on a timeline that runs only while something moves and the block is seen (its window shown and uncovered, its page shown, and the block scrolled into view), outside a glide a moving text's width fit found once for its scene and size and found again when the scene, size, Bold Text or text size changes, read as one element with each paragraph its own element in full, drawn under Increase Contrast with its words whole and nothing fainter than a quarter, settled at once when Reduce Motion comes on mid-glide, its asking items tap targets over it that follow its motion on the same timeline schedule as its moving runs, its images' stills held while it shows and handed to the painter as they load, fail or arrive, and the door's inks and quiet ink handed to the painter |

struct FaceCanvasView: View {
    let canvas: PartFace.Canvas
    let ask: ((PartFace.Call) -> Void)?
    let asking: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.facePageStage) private var pageStage
    private var pageShown: Bool { pageStage.shown }
    @State private var glide: FaceCanvasScene.Glide
    @State private var gliding = false
    @State private var room: Double = 0
    @State private var windowShown = true
    @State private var inView = true
    @State private var fits = FaceCanvasPainter.Fits()

    init(canvas: PartFace.Canvas, ask: ((PartFace.Call) -> Void)? = nil, asking: Bool = false) {
        self.canvas = canvas
        self.ask = ask
        self.asking = asking
        _glide = State(initialValue: .held(canvas.flowed { FaceCanvasText.wrap($0).map { ($0.lines, $0.pitch) } }.shown))
    }

    var body: some View {
        let drawn = laid(canvas)
        let seen = canvas.flat.compactMap(\.seen)
        let stills = FaceSourceStills.shared.states(seen)
        let watched = windowShown && inView && pageShown
        let stirs = watched && !reduceMotion && canvas.moves
        Fit(width: CGFloat(drawn.width), height: CGFloat(drawn.height)) {
            ZStack(alignment: .topLeading) {
                Color.clear
                if gliding {
                    moving(nil, drawn, stills, ticks: watched)
                } else {
                    ForEach(Array(FaceCanvasScene.runs(FaceCanvasScene.marks(glide.to)).enumerated()), id: \.offset) { _, run in
                        if run.moves {
                            moving(run.marks, drawn, stills, ticks: stirs)
                        } else {
                            Canvas { context, size in
                                painter(size, drawn, 0, stills).paint(run.marks, in: context)
                            }
                        }
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text(spoken))
            .accessibilityAddTraits(.isImage)
            .background {
                ForEach(Array(canvas.flat.filter(\.paragraph).enumerated()), id: \.offset) { _, item in
                    Color.clear.accessibilityElement().accessibilityLabel(Text(item.words.joined(separator: ", ")))
                }
            }
            .overlay {
                if let ask, canvas.asking {
                    TimelineView(schedule(ticks: stirs)) { timeline in
                        FaceCanvasAsks(canvas: drawn, ask: ask, asking: asking, time: timeline.date.timeIntervalSinceReferenceDate, still: reduceMotion)
                    }
                }
            }
        }
        #if os(macOS)
        .background(FaceWindowWatch(shown: $windowShown))
        #endif
        .onScrollVisibilityChange(threshold: 0.01) { inView = $0 }
        .onAppear { FaceSourceStills.shared.hold(seen) }
        .onDisappear { FaceSourceStills.shared.release(seen) }
        .onChange(of: seen) { old, new in
            FaceSourceStills.shared.hold(new)
            FaceSourceStills.shared.release(old)
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { room = $0 }
        .onChange(of: canvas) { _, new in
            fits.shown = [:]
            let now = Date()
            let shown = laid(new).shown
            glide = reduceMotion ? .held(shown)
                : FaceCanvasScene.Glide(from: FaceCanvasScene.snapshot(glide.marks(at: now)), to: shown, start: now)
            gliding = !reduceMotion
        }
        .onChange(of: reduceMotion) {
            if reduceMotion {
                glide = .held(laid(canvas).shown)
                gliding = false
            }
        }
        .onChange(of: legibilityWeight) { fits.shown = [:] }
        .onChange(of: dynamicTypeSize) { fits.shown = [:] }
        .onChange(of: room) {
            fits.shown = [:]
            if canvas.stretch != nil || canvas.flat.contains(where: \.paragraph) { glide = .held(laid(canvas).shown) }
        }
        .padding(style.insets)
        .accessibilityElement(children: .contain)
    }

    private func moving(_ marks: [FaceCanvasScene.Mark]?, _ drawn: PartFace.Canvas, _ stills: [String: FaceSourceStills.State],
                        ticks: Bool) -> some View {
        TimelineView(schedule(ticks: ticks)) { timeline in
            Canvas { context, size in
                painter(size, drawn, timeline.date.timeIntervalSinceReferenceDate, stills, fits: marks == nil ? nil : fits)
                    .paint(marks ?? glide.marks(at: timeline.date), in: context)
            }
            .onChange(of: timeline.date) { _, now in
                if gliding, glide.done(at: now) { gliding = false }
            }
        }
    }

    private func schedule(ticks: Bool) -> AnimationTimelineSchedule {
        .animation(minimumInterval: gliding ? nil : 1.0 / 30, paused: !ticks)
    }

    private func painter(_ size: CGSize, _ drawn: PartFace.Canvas, _ time: Double, _ stills: [String: FaceSourceStills.State],
                         fits: FaceCanvasPainter.Fits? = nil) -> FaceCanvasPainter {
        FaceCanvasPainter(scale: Double(size.width) / drawn.width, time: time, still: reduceMotion, contrast: contrast == .increased,
                          stills: stills, quiet: quiet, fits: fits, inks: style.inks)
    }

    private func laid(_ given: PartFace.Canvas) -> PartFace.Canvas {
        given.widened(to: room).flowed { FaceCanvasText.wrap($0).map { ($0.lines, $0.pitch) } }
    }

    private var spoken: String {
        let words = canvas.flat.filter { !$0.paragraph }.flatMap(\.words)
        return words.isEmpty ? "Drawing" : PartFace.oneLine(words.joined(separator: ", "), limit: 400)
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
