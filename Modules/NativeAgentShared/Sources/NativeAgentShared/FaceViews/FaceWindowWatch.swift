#if os(macOS)
import AppKit
import SwiftUI
// Blueprint: | `FaceWindowWatch.swift` | `FaceWindowWatch`: tells a face block whether its window is shown and uncovered, read when the block joins a window and each time the window's occlusion changes, never polled |

public struct FaceWindowWatch: NSViewRepresentable {
    @Binding var shown: Bool

    public init(shown: Binding<Bool>) { _shown = shown }

    public func makeNSView(context: Context) -> Watch { Watch { shown = $0 } }
    public func updateNSView(_ view: Watch, context: Context) { view.changed = { shown = $0 } }
    public static func dismantleNSView(_ view: Watch, coordinator: ()) { view.stop() }

    public final class Watch: NSView {
        var changed: (Bool) -> Void
        private var observer: NSObjectProtocol?

        init(changed: @escaping (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }
        public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        public override func hitTest(_ point: NSPoint) -> NSView? { nil }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            if let window {
                observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                                  queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.report() }
                }
            }
            Task { @MainActor [weak self] in self?.report() }
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        private func report() {
            changed(window?.isVisible == true && window?.occlusionState.contains(.visible) == true)
        }
    }
}
#endif
