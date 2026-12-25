import SwiftUI
// Blueprint: | `FaceRowView+Exposure.swift` | The finished pieces in full view on an active Today or waiting card, reported on a press or when the reader leaves |

extension EnvironmentValues {
    @Entry var pieceExposure: (@MainActor @Sendable (PartFace.Row, Bool) -> Void)? = nil
}

extension View {
    @ViewBuilder
    func reportingPiece(_ row: PartFace.Row, to report: (@MainActor @Sendable (PartFace.Row, Bool) -> Void)?) -> some View {
        if row.id.hasPrefix(KnownWord.piecePrefix), let report {
            modifier(PieceExposure(row: row, report: report))
        } else { self }
    }

    public func readingPieces(enabled: Bool = true, report: @escaping @MainActor @Sendable ([PartFace.Row]) -> Void) -> some View {
        modifier(PieceReading(enabled: enabled, report: report))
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
        content.environment(\.pieceExposure, observer)
            .onDisappear { leave() }
            .onChange(of: enabled && active) { _, now in if !now { leave() } }
    }

    private var observer: (@MainActor @Sendable (PartFace.Row, Bool) -> Void)? {
        guard enabled, active else { return nil }
        return { row, pressed in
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
    let report: @MainActor @Sendable (PartFace.Row, Bool) -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState private var entered: Bool
    @State private var visible = false

    func body(content: Content) -> some View {
        content.accessibilityFocused($entered)
            .onScrollVisibilityChange(threshold: 0.99) { visible = $0 }
            .onChange(of: voiceOver ? entered : visible) { _, shown in
                if shown { report(row, false) }
            }
    }
}
