import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `SheetCloser.swift` | A sheet's frame and way out: `ShellSheetHeader` (title and a Done word with Esc, no drawn rule under it; in place, its title and Done handed to the stage's bar), `shellSheetFrame(_:)` at a `ShellSheetSize` (in place, the stage's room with no minimum; a system sheet opened inside a stage, no wider than its room), and `closable(_:)` for a headerless sheet: the one close glyph, Esc, and a click anywhere outside it |

struct ShellSheetHeader: View {
    let title: String?
    let onDone: () -> Void

    var body: some View {
        HStack {
            if let title {
                Text(title)
                    .font(ShellType.sheetTitle)
                    .foregroundStyle(ShellInk.text)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            Button("Done", action: onDone)
                .font(ShellType.labelMedium)
                .buttonStyle(.shellPlain)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.top, NativeAgentSpacing.md)
        .padding(.bottom, NativeAgentSpacing.sm)
        .sheetBarInPlace(title, onDone)
    }
}

extension View {
    func closable(_ close: @escaping () -> Void) -> some View {
        modifier(SheetCloser(close: close))
    }

    func shellSheetFrame(_ size: ShellSheetSize) -> some View {
        modifier(PageSheetFrame(size: size))
    }
}

private struct SheetCloser: ViewModifier {
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                ShellCloseGlyph(cancels: true) { close() }
                    .padding(NativeAgentSpacing.md)
            }
            .background { ClickAwayCloser(close: close) }
    }
}

private struct ClickAwayCloser: NSViewRepresentable {
    let close: () -> Void
    func makeNSView(context: Context) -> ClickAwayView { ClickAwayView(close: close) }
    func updateNSView(_ view: ClickAwayView, context: Context) { view.close = close }
    static func dismantleNSView(_ view: ClickAwayView, coordinator: ()) { view.stop() }
}

final class ClickAwayView: NSView {
    var close: () -> Void
    private var monitors: [Any] = []

    init(close: @escaping () -> Void) {
        self.close = close
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.away() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let sheet = self.window, event.window !== sheet,
                      !(event.window.map { $0.isDescendant(of: sheet) } ?? false) else { return }
                self.away()
            }
            return event
        }) { monitors.append(local) }
    }

    private func away() {
        guard window != nil else { return }
        close()
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}

private extension NSWindow {
    func isDescendant(of sheet: NSWindow) -> Bool {
        var parent = self.parent ?? sheetParent
        while let window = parent {
            if window === sheet { return true }
            parent = window.parent ?? window.sheetParent
        }
        return false
    }
}
