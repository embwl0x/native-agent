import CoreGraphics
import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `KGGraphCanvas.swift` | Graph drawing, selection and hit testing |

// Keep layout dependency-free with ten fixed relaxation rounds; Canvas needs gesture hit-testing because it has no per-node tap hook.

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
                // Edges first so node circles overlay them.
                for edge in links {
                    guard let p1 = positions[edge.from], let p2 = positions[edge.to] else { continue }
                    var path = Path()
                    path.move(to: p1)
                    path.addLine(to: p2)
                    ctx.stroke(path, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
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
                            .font(.caption2).foregroundColor(.primary)
                        var labelContext = ctx
                        labelContext.clip(to: Path(frame))
                        labelContext.draw(text, in: frame)
                    }
                }
                        }
                        .background(TodayPalette.cardFill, in: RoundedRectangle(cornerRadius: TodayMetrics.cardRadius, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: TodayMetrics.cardRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: TodayMetrics.cardRadius, style: .continuous)
                                .strokeBorder(TodayPalette.cardStroke, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .accessibilityLabel("Knowledge graph")
                        .accessibilityChildren {
                            ForEach(nodes, id: \.id) { accessibleNode($0) }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onEnded { value in
                                    hitTest(at: value.location)
                                }
                        )
                        if nodes.isEmpty {
                            ContentUnavailableView(
                                "No renderable graph nodes",
                                systemImage: "exclamationmark.triangle",
                                description: Text("The graph response did not contain valid node identifiers.")
                            )
                            .allowsHitTesting(false)
                        }
                    }
                case .tooLarge(let entityCount):
                    ContentUnavailableView(
                        "Graph is too large to render",
                        systemImage: "exclamationmark.triangle",
                        description: Text("\(entityCount) entities exceed the safe graph limit. Narrow the filters to render this view.")
                    )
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
    }

    private func accessibleNode(_ entity: FaceGraphEntity) -> some View {
        let selectionValue = selectedId == entity.id ? "Selected" : ""
        return Button(action: { selectedId = entity.id }) {
            Text(verbatim: entity.name)
        }
        .accessibilityValue(Text(verbatim: selectionValue))
    }

    private func hitTest(at point: CGPoint) {
        var best: (id: String, dist: CGFloat)?
        for (id, p) in positions {
            let dx = p.x - point.x
            let dy = p.y - point.y
            let d = (dx * dx + dy * dy).squareRoot()
            if d <= hitRadius, best.map({ d < $0.dist }) ?? true {
                best = (id, d)
            }
        }
        if let hit = best {
            selectedId = hit.id
        }
    }

}
