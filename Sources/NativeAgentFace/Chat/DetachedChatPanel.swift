import Foundation
import NativeAgentShared
import SwiftUI
import AppKit
// Blueprint: | `DetachedChatPanel.swift` | `DetachedChatWindowController`: session windows, pins, frames and focus; those that come back with the window draw what it holds, before the body is there, and leave the keyboard where the user has it |

final class DetachedChatPanel: NSPanel {
    let sessionId: String

    init(sessionId: String, contentRect: NSRect) {
        self.sessionId = sessionId
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.fullScreenAuxiliary, .participatesInCycle]
        self.titlebarAppearsTransparent = true
        self.titleVisibility = .visible
        self.isMovableByWindowBackground = false
        self.animationBehavior = .documentWindow
        self.contentMinSize = NSSize(width: 420, height: 320)
    }

    var autosaveKey: String { "DetachedChatPanel.\(sessionId)" }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var acceptsFirstResponder: Bool { true }
}


@MainActor
final class DetachedChatWindowController: NSObject, NSWindowDelegate {
    static let shared = DetachedChatWindowController()

    private var panels: [String: DetachedChatPanel] = [:]
    private var frames: [String: WindowFrame] = [:]
    private weak var appModel: AppModel?
    private let defaults = UserDefaults.standard
    private var restored = false

    static let persistKey = "NativeAgent.detachedChatSessionIds"

    private override init() { super.init() }

    func attach(appModel: AppModel) {
        self.appModel = appModel
    }


    func applyAppearanceToOpenPanels(_ appearance: NSAppearance?) {
        for panel in panels.values where panel.appearance != appearance {
            panel.appearance = appearance
        }
    }

    var detachedSessionIDs: [String] { panels.keys.sorted() }

    func isDetached(_ sessionId: String) -> Bool {
        panels[sessionId] != nil
    }

    private static func clampFrameToScreen(_ frame: NSRect, near point: NSPoint) -> NSRect {
        let room = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
        return room.map { WindowFrame.fit(frame, in: $0) } ?? frame
    }

    @discardableResult
    func open(sessionId: String, origin: NSPoint? = nil) async -> FaceReply {
        if let existing = panels[sessionId] {
            existing.makeKeyAndOrderFront(nil)
            return .acknowledged
        }
        guard let appModel else {
            return .failed(WireFailure(code: "chat_model_unavailable", message: "The conversation window has no attached model.",
                                       cause: nil, effects: .none))
        }
        let title: String
        do {
            guard case .result(.object(let fields)) = try await appModel.checkedFaceAct(.pinConversation(session: sessionId)),
                  case .bool? = fields["changed"] else {
                throw appModel.chatProtocolFailure("the pinned conversation result.")
            }
            guard case .available(let currentTitle)? = appModel.chatTitle(sessionId) else {
                throw appModel.chatProtocolFailure("the pinned conversation's window title.")
            }
            title = currentTitle
        } catch {
            appModel.setFailureStatus(error, action: "open the conversation window")
            if let failure = error as? WireFailure { return .failed(failure) }
            return .failed(WireFailure(code: "detached_open_failed", message: "The conversation window could not be opened.",
                                       cause: error.localizedDescription, effects: .unknown))
        }
        mount(sessionId: sessionId, origin: origin, title: title, appModel: appModel)
        return .acknowledged
    }

    private func mount(sessionId: String, origin: NSPoint?, title: String?, appModel: AppModel, returning: Bool = false) {
        if let existing = panels[sessionId] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let size = NSSize(width: 520, height: 600)
        let initialFrame: NSRect
        if let origin {
            let raw = NSPoint(x: origin.x, y: origin.y - size.height)
            initialFrame = Self.clampFrameToScreen(NSRect(origin: raw, size: size),
                                                   near: origin)
        } else {
            initialFrame = NSRect(origin: .zero, size: size)
        }

        let panel = DetachedChatPanel(
            sessionId: sessionId,
            contentRect: initialFrame
        )
        let view = DetachedChatPanelView(sessionId: sessionId, transcriptHandle: .init()).environment(appModel).macFaceStyle()
        if let title { panel.title = title }
        panel.appearance = AppearanceController.shared.appearance
        panel.contentViewController = NSHostingController(rootView: AnyView(view))
        panel.delegate = self

        let frame = WindowFrame(panel, name: panel.autosaveKey)
        frames[sessionId] = frame
        if !frame.restored, origin == nil {
            panel.center()
            WindowFrame.fit(panel)
        }

        panels[sessionId] = panel

        addToPersist(sessionId)
        if returning { WindowSuccession.shared.stand(panel) } else { panel.makeKeyAndOrderFront(nil) }
    }

    func updateTitle(sessionId: String, title: String) {
        guard !title.isEmpty, let panel = panels[sessionId], panel.title != title else { return }
        panel.title = title
    }

    func close(sessionId: String) {
        panels[sessionId]?.close()
    }

    func focus(sessionId: String) {
        panels[sessionId]?.makeKeyAndOrderFront(nil)
    }

    func restoreFromPersist() {
        guard !restored, let appModel else { return }
        restored = true
        Task { @MainActor in
            for session in persistedSet() {
                let row = appModel.face.slot(.session(session)).value(as: SessionRowFace.self)
                mount(sessionId: session, origin: nil, title: row?.title, appModel: appModel, returning: true)
            }
        }
    }

    private func persistedSet() -> [String] {
        let raw = defaults.string(forKey: Self.persistKey) ?? ""
        var seen = Set<String>()
        return raw.split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func saveSet(_ ids: [String]) {
        if ids.isEmpty {
            defaults.removeObject(forKey: Self.persistKey)
        } else {
            defaults.set(ids.joined(separator: ","), forKey: Self.persistKey)
        }
    }

    private func addToPersist(_ sessionId: String) {
        var ids = persistedSet()
        guard !ids.contains(sessionId) else { return }
        ids.append(sessionId)
        saveSet(ids)
    }

    private func removeFromPersist(_ sessionId: String) {
        let ids = persistedSet().filter { $0 != sessionId }
        saveSet(ids)
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? DetachedChatPanel else { return }
        let sessionId = panel.sessionId
        panels.removeValue(forKey: sessionId)
        frames.removeValue(forKey: sessionId)?.end()
        removeFromPersist(sessionId)
    }
}
