import SwiftUI
// Blueprint: | `FaceCanvasReading.swift` | The original words and names of a drawing in group order, keyed by the marks in the scene. Exploring a name is separate from asking about it. Both the drawing and its reading use the same question, held in the conversation or the phone draft. The reading is drawn for VoiceOver and at accessibility text sizes; elsewhere the phone offers only the question about a chosen name |

#if os(iOS)
extension EnvironmentValues {
    @Entry public var drawingQuestion: (@MainActor @Sendable (String) -> Void)? = nil
    @Entry public var drawingAttachment: InHand? = nil
}
#endif

struct FaceCanvasQuestion: Sendable {
    let attached: String?
    let ask: @MainActor @Sendable (String) -> Void
}

extension EnvironmentValues {
    @Entry var canvasQuestion: FaceCanvasQuestion? = nil
}

struct FaceCanvasReading: View {
    struct Row: Identifiable {
        struct ID: Hashable {
            let mark: String
            let name: String?
        }

        let id: ID
        let words: String
        let depth: Int
        let group: Bool
    }

    let scene: FaceCanvasScene
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.canvasQuestion) private var question
    @State private var open = false

    private var rows: [Row] {
        var rows: [Row] = []
        var named = Set<String>()
        func key(_ node: FaceCanvasScene.Node, _ name: String?) -> Row.ID {
            if let name, node.item.id == nil, named.insert(name).inserted { return .init(mark: "", name: name) }
            return .init(mark: node.id, name: name)
        }
        func read(_ items: [PartFace.Canvas.Item], _ nodes: [FaceCanvasScene.Node], depth: Int) {
            for (item, node) in zip(items, nodes.suffix(items.count)) {
                var lines = item.words
                if let label = item.ask?.label, !lines.contains(label) { lines.append(label) }
                if let name = item.about, !lines.contains(name) { lines.append(name) }
                if !lines.isEmpty {
                    rows.append(Row(id: key(node, item.about), words: lines.joined(separator: "\n"),
                                    depth: depth, group: item.kind == "group"))
                }
                let names = PartFace.Named.runs(item.named, "text", in: item.text ?? "")
                var seen = Set<String>()
                for run in names where seen.insert(run.about).inserted && run.about != item.about {
                    rows.append(Row(id: key(node, run.about), words: run.about, depth: depth + 1, group: false))
                }
                if let children = item.items { read(children, node.nodes, depth: depth + 1) }
            }
        }
        read(scene.original.items, scene.nodes, depth: 0)
        return rows
    }

    var body: some View {
        let selected = attention?.canvasSelection.flatMap { scene.names.contains($0) ? $0 : nil }
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if let selected {
                Text("Selected " + selected)
                if !open, let question { ask(selected, question) }
            }
            if let attached = question?.attached { Text("Attached to question " + attached) }
            Button { open.toggle() } label: {
                Label(open ? "Close reading" : "Read drawing", systemImage: open ? "chevron.up" : "text.alignleft")
            }
            if open {
                ForEach(rows) { row in
                    let words = Text(verbatim: row.words).fontWeight(row.group ? .bold : .regular)
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                        if let name = row.id.name {
                            Button { attention?.explore(name) } label: { words }
                                .accessibilityAddTraits(selected == name ? .isSelected : [])
                                .accessibilityValue(question?.attached.map { "Attached to question " + $0 } ?? "")
                                .accessibilityActions {
                                    if let question { Button("Ask about this") { question.ask(name) } }
                                }
                            if let question { ask(name, question) }
                        } else { words }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(NativeAgentSpacing.sm)
                    .overlay {
                        if let selected, selected == row.id.name {
                            RoundedRectangle(cornerRadius: FaceInk.chip).strokeBorder(.primary, lineWidth: 2).allowsHitTesting(false)
                        }
                    }
                    .padding(.leading, CGFloat(row.depth) * NativeAgentSpacing.sm)
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .font(.body)
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .transaction { $0.disablesAnimations = true; $0.animation = nil }
    }

    private func ask(_ name: String, _ question: FaceCanvasQuestion) -> some View {
        Button("Ask about this") { question.ask(name) }
            .fontWeight(.semibold)
            .accessibilityValue(name)
    }
}

#if os(iOS)
struct FaceCanvasAsk: View {
    let name: String
    @Environment(\.canvasQuestion) private var question

    var body: some View {
        if let question, question.attached != name {
            Button("Ask about " + name) { question.ask(name) }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
        }
    }
}
#endif
