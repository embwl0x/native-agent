import SwiftUI
// Blueprint: | `FaceCanvasRun.swift` | One run of a canvas scene in its own Canvas, drawn again only when its version, its look (the inks, contrast, stills and the name pointed at) or the hand on one of its own marks changed; a live one on a timeline, on the main thread through a glide and off it after, its texts' width fits kept between frames once it is not gliding |

struct FaceCanvasRun: View, Equatable {
    struct Look: Equatable, Sendable {
        let still: Bool
        let contrast: Bool
        let stills: [String: FaceSourceStills.State]
        let quiet: Color?
        let inks: FaceStyle.Inks
        let name: String?
        let bold: Bool
    }

    let scene: FaceCanvasScene
    let index: Int
    let look: Look
    let standing: FaceCanvasScene.Standing?
    let glides: Bool
    let ticks: Bool
    let done: () -> Void
    @State private var fits = FaceCanvasPainter.Fits()

    nonisolated static func == (one: Self, two: Self) -> Bool {
        one.scene.version == two.scene.version && one.index == two.index && one.look == two.look && one.standing == two.standing
            && one.glides == two.glides && one.ticks == two.ticks
    }

    var body: some View {
        timed.onChange(of: look.bold) { fits = FaceCanvasPainter.Fits() }
    }

    @ViewBuilder private var timed: some View {
        if glides || ticks {
            TimelineView(.animation(minimumInterval: glides ? nil : 1.0 / 30, paused: !ticks)) { timeline in
                drawing(at: timeline.date).onChange(of: timeline.date) { _, now in if glides, scene.progress(at: now) == nil { done() } }
            }
        } else {
            drawing(at: Date())
        }
    }

    private func drawing(at now: Date) -> some View {
        let marks = FaceCanvasScene.marks(scene.runs[index].nodes, at: glides ? scene.progress(at: now) : nil, standing)
        let brush = FaceCanvasPainter(time: now.timeIntervalSinceReferenceDate, still: look.still, contrast: look.contrast, stills: look.stills,
                                      quiet: look.quiet, fits: glides ? nil : fits, inks: look.inks, name: look.name)
        let width = scene.width
        return Canvas(rendersAsynchronously: ticks && !glides) { @Sendable context, size in
            brush.paint(marks, across: size.width, of: width, in: context)
        }
    }
}

extension FaceSourceStills.State: Equatable {
    public static func == (one: Self, two: Self) -> Bool {
        switch (one, two) {
        case (.loading, .loading): true
        case (.failed(let one), .failed(let two)): one == two
        case (.ready(let one), .ready(let two)): one.image === two.image
        default: false
        }
    }
}
