import NativeAgentShared
import SwiftUI
// Blueprint: | `KGMapView.swift` | The knowledge map on its page: made off the main actor from everything in the graph, so a filter hides without moving anything, the last map staying until the next is ready; a page capture draws the one made for it before it began; under it the kinds drawn and the way back to all of it |

struct KGMapView: View {
    let source: KGMap.Source
    let shown: Set<String>
    let found: Set<String>?
    @Binding var selectedID: String?
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.quietCaptureSession) private var capture
    @State private var map: KGMap?
    @State private var showsAll = 0

    var body: some View {
        let map = offscreen ? capture?.graph : self.map
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Group {
                if let map {
                    if map.things.isEmpty {
                        NativeEmptyState(title: "I can't draw these entities",
                                         detail: "None of them has an identifier I can place. Choose List under Drawing to read them.")
                    } else {
                        KGMapDrawing(map: map, shown: shown, found: found, selectedID: $selectedID, showsAll: showsAll)
                    }
                } else { ShellLoadingState(text: "Laying out what I know…") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .shellCard()
            HStack(alignment: .top, spacing: NativeAgentSpacing.md) {
                legend(KGMap.kinds(source.entities.filter { shown.contains($0.id) }))
                Button("Show all of it") { showsAll += 1 }.font(ShellType.label).buttonStyle(.shellPlain).disabled(map?.things.isEmpty != false)
            }
            .padding(.horizontal, NativeAgentSpacing.xs)
        }
        .task(id: source) {
            let known = KGMapPlace.spots
            guard !offscreen, let made = await KGMap.laidOut(source, known: known), !Task.isCancelled else { return }
            KGMapPlace.keep(Dictionary(zip(made.things.map(\.id), made.spots).filter { known[$0.0] == nil }, uniquingKeysWith: { first, _ in first }))
            self.map = made
        }
    }

    private func legend(_ kinds: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: NativeAgentSpacing.md, alignment: .leading)],
                  alignment: .leading, spacing: NativeAgentSpacing.xs) {
            ForEach(kinds, id: \.self) { kind in
                HStack(spacing: NativeAgentSpacing.xs) {
                    Circle().fill(KGGraphPalette.color(kind)).frame(width: NativeAgentSpacing.sm, height: NativeAgentSpacing.sm)
                    Text(kind.capitalized).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct KGMapDrawing: NSViewRepresentable {
    let map: KGMap
    let shown: Set<String>
    let found: Set<String>?
    @Binding var selectedID: String?
    let showsAll: Int

    final class Coordinator { var showsAll = 0 }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> KGMapSurface { KGMapSurface() }

    func updateNSView(_ surface: KGMapSurface, context: Context) {
        surface.offscreen = context.environment.quietOffscreenRead
        surface.calm = context.environment.accessibilityReduceMotion
        surface.contrast = context.environment.colorSchemeContrast == .increased
        surface.choose = { selectedID = $0 }
        surface.show(map, shown: shown, found: found, selected: selectedID)
        if context.coordinator.showsAll != showsAll {
            context.coordinator.showsAll = showsAll
            surface.showAll()
        }
    }

    static func dismantleNSView(_ surface: KGMapSurface, coordinator: Coordinator) { surface.leave() }
}
