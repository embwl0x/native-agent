import CoreGraphics
import Foundation
import NativeAgentShared
// Blueprint: | `KGGraphCanvasLayout.swift` | Checked graph admission, labels past 18 characters cut at the last word break 8 or more characters in, else at 18, the kinds drawn in catalog order, label placement and geometry |

enum KGGraphCanvasLayout {
    static func compactLabel(_ name: String) -> String {
        let normalized = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard normalized.count > 18 else { return normalized }
        let cut = normalized.prefix(18)
        let words = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return String(words.count >= 8 ? words : cut) + "…"
    }

    static func kinds(_ entities: [FaceGraphEntity]) -> [String] {
        let present = Set(entities.map(\.kind))
        let known = KnowledgeGraphFilterCatalog.selectableKinds.filter(present.contains)
        return known + present.subtracting(known).sorted()
    }

    static func labelFrames(
        entities: [FaceGraphEntity], positions: [String: CGPoint], in size: CGSize,
        selectedID: String?, nodeRadius: CGFloat
    ) -> [String: CGRect] {
        guard size.width >= 24, size.height >= 20 else { return [:] }
        let width = min(100, size.width - 8)
        let height: CGFloat = 16
        let candidates = entities.count > 40 ? entities.filter { $0.id == selectedID } : entities
        let ordered = candidates.sorted {
            if ($0.id == selectedID) != ($1.id == selectedID) { return $0.id == selectedID }
            return $0.id < $1.id
        }
        var frames: [String: CGRect] = [:]
        for entity in ordered {
            guard let point = positions[entity.id] else { continue }
            let x = min(max(4, point.x - width / 2), size.width - width - 4)
            for y in [point.y + nodeRadius + 6, point.y - nodeRadius - height - 6] {
                let frame = CGRect(x: x, y: y, width: width, height: height)
                guard frame.minY >= 2, frame.maxY <= size.height - 2 else { continue }
                guard !frames.values.contains(where: { $0.insetBy(dx: -3, dy: -2).intersects(frame) }) else { continue }
                guard !positions.values.contains(where: {
                    CGRect(x: $0.x - nodeRadius, y: $0.y - nodeRadius,
                           width: nodeRadius * 2, height: nodeRadius * 2).intersects(frame)
                }) else { continue }
                frames[entity.id] = frame
                break
            }
        }
        return frames
    }

    static let maximumRenderableEntities = 200

    enum RenderSafety: Equatable {
        case render(entityCount: Int)
        case tooLarge(entityCount: Int)
    }

    static func renderSafety(entityCount: Int) -> RenderSafety {
        return entityCount <= maximumRenderableEntities
            ? .render(entityCount: entityCount)
            : .tooLarge(entityCount: entityCount)
    }

    static func hasUsableID(_ entity: FaceGraphEntity) -> Bool {
        !entity.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func canonicalEntities(_ entities: [FaceGraphEntity]) -> [FaceGraphEntity] {
        var seen = Set<String>()
        return entities
            .filter(hasUsableID)
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.id < $1.id }
    }

    static func visibleEdges(_ edges: [FaceGraphEdge], among entities: [FaceGraphEntity]) -> [FaceGraphEdge] {
        let ids = Set(entities.map(\.id))
        var seen = Set<String>()
        return edges
            .filter { ids.contains($0.from) && ids.contains($0.to) }
            .filter { seen.insert($0.drawingID).inserted }
            .sorted { $0.drawingID < $1.drawingID }
    }

    static func signature(entities: [FaceGraphEntity], edges: [FaceGraphEdge]) -> String {
        let nodePart = entities.map(\.id).joined(separator: "|")
        let edgePart = edges.map(\.drawingID).joined(separator: "|")
        return "\(nodePart)#\(edgePart)"
    }

    static func positions(
        entities: [FaceGraphEntity],
        edges: [FaceGraphEdge],
        in size: CGSize,
        nodeRadius: CGFloat
    ) -> [String: CGPoint] {
        let nodes = canonicalEntities(entities)
        guard !nodes.isEmpty,
              nodes.count <= maximumRenderableEntities,
              size.width > 1,
              size.height > 1 else { return [:] }
        let liveEdges = visibleEdges(edges, among: nodes)
        let ids = nodes.map(\.id)
        let area = Double(size.width) * Double(size.height)
        let k = min(50.0, (area / Double(ids.count)).squareRoot())
        var positions: [String: CGPoint] = [:]
        for id in ids {
            let hash = StableHash.fnv1a64(id)
            let x = Double(hash & 0xFFFF) / 65535.0
            let y = Double((hash >> 16) & 0xFFFF) / 65535.0
            positions[id] = CGPoint(
                x: CGFloat(x) * size.width * 0.8 + size.width * 0.1,
                y: CGFloat(y) * size.height * 0.8 + size.height * 0.1
            )
        }

        var temperature = max(size.width, size.height) / 10
        let iterations = 10
        for iteration in 0..<iterations {
            var displacement: [String: CGPoint] = Dictionary(
                uniqueKeysWithValues: ids.map { ($0, .zero) }
            )
            for (index, firstID) in ids.enumerated() {
                guard !Task.isCancelled else { return [:] }
                guard let first = positions[firstID] else { continue }
                for secondID in ids.dropFirst(index + 1) {
                    guard let second = positions[secondID],
                          let firstDisplacement = displacement[firstID],
                          let secondDisplacement = displacement[secondID] else { continue }
                    var dx = Double(first.x - second.x)
                    var dy = Double(first.y - second.y)
                    var distance = (dx * dx + dy * dy).squareRoot()
                    if distance < 0.01 {
                        dx = 0.1
                        dy = 0.1
                        distance = 0.1414
                    }
                    let force = (k * k) / distance
                    let ux = dx / distance
                    let uy = dy / distance
                    displacement[firstID] = CGPoint(
                        x: firstDisplacement.x + CGFloat(ux * force),
                        y: firstDisplacement.y + CGFloat(uy * force)
                    )
                    displacement[secondID] = CGPoint(
                        x: secondDisplacement.x - CGFloat(ux * force),
                        y: secondDisplacement.y - CGFloat(uy * force)
                    )
                }
            }
            for edge in liveEdges {
                guard let first = positions[edge.from], let second = positions[edge.to],
                      let firstDisplacement = displacement[edge.from],
                      let secondDisplacement = displacement[edge.to] else { continue }
                let dx = Double(first.x - second.x)
                let dy = Double(first.y - second.y)
                let distance = max(0.01, (dx * dx + dy * dy).squareRoot())
                let force = (distance * distance) / k
                let ux = dx / distance
                let uy = dy / distance
                displacement[edge.from] = CGPoint(
                    x: firstDisplacement.x - CGFloat(ux * force),
                    y: firstDisplacement.y - CGFloat(uy * force)
                )
                displacement[edge.to] = CGPoint(
                    x: secondDisplacement.x + CGFloat(ux * force),
                    y: secondDisplacement.y + CGFloat(uy * force)
                )
            }
            for id in ids {
                guard let delta = displacement[id], let position = positions[id] else { continue }
                let magnitude = (Double(delta.x) * Double(delta.x) + Double(delta.y) * Double(delta.y)).squareRoot()
                guard magnitude > 0.01 else { continue }
                let limited = min(magnitude, Double(temperature))
                let x = Double(position.x) + Double(delta.x) / magnitude * limited
                let y = Double(position.y) + Double(delta.y) / magnitude * limited
                positions[id] = CGPoint(
                    x: CGFloat(max(nodeRadius, min(Double(size.width) - Double(nodeRadius), x))),
                    y: CGFloat(max(nodeRadius, min(Double(size.height) - Double(nodeRadius), y)))
                )
            }
            temperature *= 1 - Double(iteration + 1) / Double(iterations + 1)
        }
        return positions
    }
}
