import SwiftUI
// Blueprint: | `FaceRowView+Exposure.swift` | Changes on Today and news on the waiting card, reported from full view or VoiceOver focus when the reader leaves or presses a piece |

extension EnvironmentValues {
    @Entry var pieceExposure: FaceAction<(PartFace.Row, Bool)>? = nil
    @Entry var readingNews = false
}

extension View {
    @ViewBuilder
    func reportingPiece(_ row: PartFace.Row, includingNews: Bool, to report: FaceAction<(PartFace.Row, Bool)>?) -> some View {
        if let report, row.isTodayChange || includingNews && row.id.hasPrefix("news:") {
            modifier(PieceExposure(row: row, report: report))
        } else { self }
    }

    public func readingPieces(enabled: Bool = true, includingNews: Bool = false, report: @escaping @MainActor @Sendable ([PartFace.Row]) -> Void) -> some View {
        modifier(PieceReading(enabled: enabled, report: report)).environment(\.readingNews, includingNews)
    }
}

private struct PieceReading: ViewModifier {
    let enabled: Bool
    let report: @MainActor @Sendable ([PartFace.Row]) -> Void
    @State private var seen: [String: PartFace.Row] = [:]
    #if os(macOS)
    @Environment(\.appearsActive) private var active
    #else
    @Environment(\.scenePhase) private var scene
    private var active: Bool { scene == .active }
    #endif

    func body(content: Content) -> some View {
        content.faceAction(\.pieceExposure, observer)
            .onDisappear { leave() }
            .onChange(of: enabled && active) { _, now in if !now { leave() } }
    }

    private var observer: (@MainActor @Sendable ((PartFace.Row, Bool)) -> Void)? {
        guard enabled, active else { return nil }
        return { piece in
            let (row, pressed) = piece
            seen[row.id] = row
            if pressed { leave() }
        }
    }

    private func leave() {
        guard !seen.isEmpty else { return }
        let rows = Array(seen.values)
        seen.removeAll()
        report(rows)
    }
}

private struct PieceExposure: ViewModifier {
    let row: PartFace.Row
    let report: FaceAction<(PartFace.Row, Bool)>
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState private var entered: Bool
    @State private var visible = false

    func body(content: Content) -> some View {
        content.accessibilityFocused($entered)
            .onScrollVisibilityChange(threshold: 0.99) { visible = $0 }
            .onChange(of: voiceOver ? entered : visible) { _, shown in
                if shown { report((row, false)) }
            }
            .onChange(of: row) { _, next in
                if voiceOver ? entered : visible { report((next, false)) }
            }
    }
}
