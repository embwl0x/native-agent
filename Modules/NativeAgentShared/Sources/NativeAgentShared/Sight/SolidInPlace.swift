import CoreGraphics
import Foundation
import SceneKit
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `SolidInPlace.swift` | `SolidInPlace`: a 3D object standing in a conversation or in the open piece, turned by a drag and tilted a little, a press on it told to its place, a drag up or down the phone left to the conversation; drawn only when it changes, its own movement held still when the reader asks for calm, and why when it can't be read |

public struct SolidInPlace: View {
    private struct Wish: Equatable {
        let file: URL?
        let shown: Bool
    }

    private let file: URL?
    private let shown: Bool
    private let calm: Bool
    private let pressed: (Int) -> Void
    @State private var solid: SolidScene?
    @State private var trouble: String?

    public init(file: URL?, shown: Bool, calm: Bool, pressed: @escaping (Int) -> Void) {
        (self.file, self.shown, self.calm, self.pressed) = (file, shown, calm, pressed)
    }

    public var body: some View {
        ZStack {
            Color.clear.allowsHitTesting(false)
            if shown, let solid { SolidStage(solid: solid, calm: calm, pressed: pressed) }
            else if let trouble { Text(trouble).font(.caption).padding(NativeAgentSpacing.sm).allowsHitTesting(false) }
        }
        .task(id: Wish(file: file, shown: shown)) {
            (solid, trouble) = (nil, nil)
            guard shown, let file else { return }
            do {
                let scene = try await Self.opened(file)
                if !Task.isCancelled { solid = scene }
            } catch { if !Task.isCancelled { trouble = error.localizedDescription } }
        }
        .accessibilityLabel("3D object")
        .accessibilityHint("Drag to turn it")
    }

    @concurrent nonisolated private static func opened(_ file: URL) async throws -> sending SolidScene { try SolidScene(file) }
}

@MainActor
final class SolidView: SCNView {
    var pressed: (Int) -> Void = { _ in }
    private var solid: SolidScene?
    private var turned = 0.0
    private var tilted = 0.0

    init() {
        super.init(frame: .zero, options: nil)
        antialiasingMode = .multisampling4X
        autoenablesDefaultLighting = true
        allowsCameraControl = false
        rendersContinuously = false
#if os(iOS)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
#endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ solid: SolidScene, calm: Bool) {
        if self.solid !== solid {
            self.solid = solid
            scene = solid.scene
            pointOfView = solid.camera
            solid.turn(to: turned, tilted: tilted)
        }
        solid.scene.isPaused = calm
    }

    private func turn(_ across: Double, _ down: Double) {
        turned -= across * 0.5
        tilted = min(70, max(-50, tilted + down * 0.4))
        solid?.turn(to: turned, tilted: tilted)
    }

#if os(macOS)
    private var last: NSPoint?
    private var dragged = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with event: NSEvent) { unsafe nextResponder?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { unsafe nextResponder?.magnify(with: event) }

    override func mouseDown(with event: NSEvent) { (last, dragged) = (event.locationInWindow, false) }

    override func mouseDragged(with event: NSEvent) {
        guard let last else { return }
        let now = event.locationInWindow
        guard dragged || hypot(now.x - last.x, now.y - last.y) > 3 else { return }
        dragged = true
        turn(now.x - last.x, last.y - now.y)
        self.last = now
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged { pressed(event.clickCount) }
        last = nil
    }
#else
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: self)
        return abs(speed.x) > abs(speed.y)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let moved = pan.translation(in: self)
        turn(moved.x, moved.y)
        pan.setTranslation(.zero, in: self)
    }

    @objc private func tapped() { pressed(1) }
#endif
}

#if os(macOS)
private struct SolidStage: NSViewRepresentable {
    let solid: SolidScene
    let calm: Bool
    let pressed: (Int) -> Void

    func makeNSView(context: Context) -> SolidView { SolidView() }

    func updateNSView(_ view: SolidView, context: Context) {
        view.pressed = pressed
        view.show(solid, calm: calm)
    }

    static func dismantleNSView(_ view: SolidView, coordinator: ()) { view.scene = nil }
}
#else
private struct SolidStage: UIViewRepresentable {
    let solid: SolidScene
    let calm: Bool
    let pressed: (Int) -> Void

    func makeUIView(context: Context) -> SolidView { SolidView() }

    func updateUIView(_ view: SolidView, context: Context) {
        view.pressed = pressed
        view.show(solid, calm: calm)
    }

    static func dismantleUIView(_ view: SolidView, coordinator: ()) { view.scene = nil }
}
#endif
