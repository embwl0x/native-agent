import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeBoard.swift` | A board from Make as its drawing, fitted to the screen and pinched as large as it needs to be read |

struct MadeBoard: View {
    let file: URL
    @State private var board: BoardDocument?
    @State private var isUnreadable = false
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    var body: some View {
        GeometryReader { bounds in
            if let board {
                let shown = Self.held(zoom * pinch)
                ScrollView([.horizontal, .vertical]) {
                    let geometry = BoardGeometry(cards: [:], textScale: textScale)
                    Canvas { context, size in
                        BoardPainter.paint(&context, palette: MobileDeskBoard.palette(textScale: textScale), size: size, document: board,
                                           camera: geometry.fit(board, in: size, minimumScale: 0), chosen: nil, joining: nil,
                                           cards: [:], textScale: textScale)
                    }
                    .frame(width: bounds.size.width * shown, height: bounds.size.height * shown)
                }
                .gesture(MagnifyGesture().updating($pinch) { value, pinch, _ in pinch = value.magnification }
                    .onEnded { zoom = Self.held(zoom * $0.magnification) })
                .accessibilityElement()
                .accessibilityLabel("A board")
                .accessibilityValue(board.elements.compactMap { $0.string("text")?.trimmedNonEmpty }.joined(separator: ", "))
            } else if isUnreadable {
                Text("I couldn't read this board.").font(.callout).foregroundStyle(AlivePalette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            let read = await Task.detached(priority: .userInitiated) { [file] in
                try? BoardDocument(String(contentsOf: file, encoding: .utf8))
            }.value
            board = read
            isUnreadable = read == nil
        }
    }

    private static func held(_ zoom: CGFloat) -> CGFloat { min(max(zoom, 1), 6) }
}
