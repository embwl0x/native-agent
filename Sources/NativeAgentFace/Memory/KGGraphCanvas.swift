import CoreGraphics
import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `KGGraphCanvas.swift` | Graph drawing (quiet edges, the selected entity's edges in full ink), selection, hit testing, each node's kind in its accessible value and a visual legend of the kinds drawn |

struct KGGraphCanvas: View {
    let entities: [FaceGraphEntity]
    let edges: [FaceGraphEdge]
    @Binding var selectedId: String?

    @State private var positions: [String: CGPoint] = [:]
    @State private var memo = GraphMemo()

    private let nodeRadius: CGFloat = 14
    private let hitRadius: CGFloat = 22

    private struct PreparedGraph {
        let nodes: [FaceGraphEntity]
        let links: [FaceGraphEdge]
        let signature: String

        init(entities: [FaceGraphEntity], edges: [FaceGraphEdge]) {
            let nodes = KGGraphCanvasLayout.canonicalEntities(entities)
            let links = KGGraphCanvasLayout.visibleEdges(edges, among: nodes)
            self.nodes = nodes
            self.links = links
            self.signature = KGGraphCanvasLayout.signature(entities: nodes, edges: links)
        }
    }

    @MainActor
    private final class GraphMemo {
        private var cachedEntities: [FaceGraphEntity] = []
        private var cachedEdges: [FaceGraphEdge] = []
        private var cached: PreparedGraph?

        func prepared(entities: [FaceGraphEntity], edges: [FaceGraphEdge]) -> PreparedGraph {
            if let cached, cachedEntities == entities, cachedEdges == edges { return cached }
            let built = PreparedGraph(entities: entities, edges: edges)
            cachedEntities = entities
            cachedEdges = edges
            cached = built
            return built
        }
    }

    var body: some View {
        let current = memo.prepared(entities: entities, edges: edges)
        let nodes = current.nodes
        let links = current.links
        let signature = current.signature
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            GeometryReader { geo in
                Group {
                    switch KGGraphCanvasLayout.renderSafety(entityCount: nodes.count) {
                    case .render:
                        ZStack {
                            Canvas { ctx, size in
                    let labels = KGGraphCanvasLayout.labelFrames(
                        entities: nodes, positions: positions, in: size,
                        selectedID: selectedId, nodeRadius: nodeRadius
                    )
                    for edge in links {
                        guard let p1 = positions[edge.from], let p2 = positions[edge.to] else { continue }
                        var path = Path()
                        path.move(to: p1)
                        path.addLine(to: p2)
                        let touchesSelection = selectedId != nil && (edge.from == selectedId || edge.to == selectedId)
                        ctx.stroke(path, with: .color(touchesSelection ? NativeAgentShell.text : NativeAgentShell.tertiary),
                                   lineWidth: touchesSelection ? 1.5 : 1)
                    }
                    for entity in nodes {
                        guard let p = positions[entity.id] else { continue }
                        let color = KGGraphPalette.color(entity.kind)
                        let isSelected = entity.id == selectedId
                        if isSelected {
                            ctx.fill(
                                Path(ellipseIn: CGRect(
                                    x: p.x - nodeRadius - 4, y: p.y - nodeRadius - 4,
                                    width: (nodeRadius + 4) * 2, height: (nodeRadius + 4) * 2
                                )),
                                with: .color(color.opacity(0.25))
                            )
                        }
                        ctx.fill(
                            Path(ellipseIn: CGRect(
                                x: p.x - nodeRadius, y: p.y - nodeRadius,
                                width: nodeRadius * 2, height: nodeRadius * 2
                            )),
                            with: .color(color)
                        )
                        if let frame = labels[entity.id] {
                            let text = Text(KGGraphCanvasLayout.compactLabel(entity.name))
                                .font(ShellType.caption).foregroundStyle(ShellInk.text)
                            var labelContext = ctx
                            labelContext.clip(to: Path(frame))
                            labelContext.draw(text, in: frame)
                        }
                    }
                            }
                            .shellCard()
                            .accessibilityLabel("Knowledge graph")
                            .accessibilityChildren {
                                ForEach(nodes, id: \.id) { accessibleNode($0) }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onEnded { value in
                                        hitTest(at: value.location, nodes: nodes)
                                    }
                            )
                            if nodes.isEmpty {
                                NativeEmptyState(title: "I can't draw these entities",
                                                 detail: "None of them has an identifier I can place. Choose List under Drawing to read them.")
                                .allowsHitTesting(false)
                            }
                        }
                    case .tooLarge(let entityCount):
                        NativeEmptyState(title: "The graph is too large to draw",
                                         detail: "\(entityCount) entities are more than I can draw at once. Narrow the kinds or the time, or choose List under Drawing.")
                    }
                }
                .task(id: "\(signature):\(geo.size)") {
                    let size = geo.size
                    guard size.width > 1, size.height > 1 else { return }
                    let radius = nodeRadius
                    let worker = Task.detached(priority: .userInitiated) {
                        KGGraphCanvasLayout.positions(entities: nodes, edges: links, in: size, nodeRadius: radius)
                    }
                    let layout = await withTaskCancellationHandler {
                        await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    guard !Task.isCancelled else { return }
                    positions = layout
                }
            }
            if !nodes.isEmpty, KGGraphCanvasLayout.renderSafety(entityCount: nodes.count) == .render(entityCount: nodes.count) {
                legend(KGGraphCanvasLayout.kinds(nodes))
            }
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
        .padding(.horizontal, NativeAgentSpacing.xs)
        .accessibilityHidden(true)
    }

    private func accessibleNode(_ entity: FaceGraphEntity) -> some View {
        let kind = entity.kind.capitalized
        let selectionValue = selectedId == entity.id ? kind + ", selected" : kind
        return Button(action: { selectedId = entity.id }) {
            Text(verbatim: entity.name)
        }
        .accessibilityValue(Text(verbatim: selectionValue))
    }

    private func hitTest(at point: CGPoint, nodes: [FaceGraphEntity]) {
        var best: (id: String, dist: CGFloat)?
        for node in nodes {
            guard let p = positions[node.id] else { continue }
            let dx = p.x - point.x
            let dy = p.y - point.y
            let d = (dx * dx + dy * dy).squareRoot()
            if d <= hitRadius, best.map({ d < $0.dist }) ?? true {
                best = (node.id, d)
            }
        }
        if let hit = best {
            selectedId = hit.id
        }
    }

}
