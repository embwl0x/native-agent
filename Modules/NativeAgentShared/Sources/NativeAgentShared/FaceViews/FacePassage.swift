import SwiftUI

// Blueprint: | `FacePassage.swift` | How a row of a page comes and goes (`FacePassage`): one that moved sets out from its old group toward its new one and comes into the new one from where it stood, one that is new or gone fades; and what keeps the row being read still while others move (`FaceCarried`): the scroll is put where it will rest at once and the page is drawn off by what it moved, closing on the very spring the rows move by |

struct FacePassage: Transition {
    private static let step: CGFloat = 28
    let item: FaceItemID
    let host: FaceHost

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .modifier(FaceJourney(from: host.marks.came[item], done: phase == .willAppear ? 0 : 1))
            .offset(y: phase == .didDisappear ? host.arrivals.moves[item].map { $0.down ? Self.step : -Self.step } ?? 0 : 0)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

private struct FaceJourney: ViewModifier, Animatable {
    let from: CGFloat?
    var done: CGFloat

    nonisolated var animatableData: CGFloat {
        get { done }
        set { done = newValue }
    }

    func body(content: Content) -> some View {
        content.visualEffect { [from, done] content, place in
            content.offset(y: from.map { ($0 - place.frame(in: .named(FacePlace.space)).minY) * (1 - done) } ?? 0)
        }
    }
}

struct FaceCarried: GeometryEffect {
    let whole: CGFloat
    var done: CGFloat

    var animatableData: CGFloat {
        get { done }
        set { done = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: whole - done))
    }
}
