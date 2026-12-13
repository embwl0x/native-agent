import NativeAgentShared
import AppKit
import Observation
import QuartzCore
import SwiftUI

// Blueprint: | `AgentMark.swift` | `AgentMark`: the ring the agent points with; click-through, out of the agent's captures, gone at the user's next click, scroll or app switch |

@MainActor
final class AgentMark {
    static let outset: CGFloat = 4
    static let gap: CGFloat = 6
    static let margin: CGFloat = 8
    static let labelInset: CGFloat = 5

    private var panel: NSPanel?
    private let model = AgentMarkModel()
    private var monitors: [Any] = []
    private var activation: NSObjectProtocol?
    private var markedPID: Int32?
    private var fading = false

    func show(_ mark: MarkPresentation, name: String) async throws {
        stopListening()
        guard let panel = makePanel() else { throw FaceWireError.disconnected }
        let textFont = ShellType.appKit(ShellType.labelSize, weight: .semibold)
        let layout = Self.layout(mark, name: name, font: textFont)
        model.name = name
        model.text = mark.label
        model.nameFont = ShellType.appKit(ShellType.labelSize)
        model.textFont = textFont
        model.ring = layout.ring
        model.label = layout.label
        model.size = layout.frame.size
        markedPID = mark.pid
        let arriving = !panel.isVisible || fading
        fading = false
        panel.setFrame(layout.frame, display: true)
        if HUDMotion.reduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else if arriving {
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = NativeAgentMotion.arrivalDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }, completionHandler: nil)
        } else {
            panel.orderFrontRegardless()
        }
        listen()
        try await AgentOverlayReport.note(self, panel: panel)
    }

    func dissolve() {
        stopListening()
        guard let panel, panel.isVisible, !fading else { return }
        if HUDMotion.reduceMotion {
            panel.orderOut(nil)
            report()
            return
        }
        fading = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NativeAgentMotion.settleDuration
            panel.animator().alphaValue = 0
        }, completionHandler: ShotgunController.animationCompletion { [weak self] in
            guard let self, self.fading else { return }
            self.fading = false
            panel.orderOut(nil)
            self.report()
        })
    }

    func close() {
        stopListening()
        panel?.orderOut(nil)
        panel = nil
        fading = false
        AgentOverlayReport.forget(self)
    }

    private func report() {
        Task { @MainActor in
            do { try await AgentOverlayReport.note(self, panel: self.panel) }
            catch { ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "keep my pointing ring out of what I capture") }
        }
    }

    private func listen() {
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dissolve() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.dissolve() }
            return event
        }) { monitors.append(local) }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { self?.activated(pid) }
        }
    }

    private func stopListening() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    private func activated(_ pid: Int32?) {
        if markedPID == nil || pid != markedPID { dissolve() }
    }

    private static func layout(_ mark: MarkPresentation, name: String, font: NSFont) -> (frame: NSRect, ring: CGRect, label: CGRect) {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let target = NSRect(x: mark.x, y: primary - mark.y - mark.h, width: mark.w, height: mark.h)
        let ring = target.insetBy(dx: -outset, dy: -outset)
        let screen = NSScreen.screens.first { $0.frame.intersects(ring) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? ring
        let labelHeight = ceil(font.ascender - font.descender + font.leading) + 2 * labelInset
        let words = (name.isEmpty ? "" : name + "   ") + mark.label
        let measured = ceil((words as NSString).size(withAttributes: [.font: font]).width) + 30
        let width = min(measured, max(120, visible.width - 2 * margin))
        let below = ring.minY - gap - labelHeight >= visible.minY
        let y = below ? ring.minY - gap - labelHeight : min(ring.maxY + gap, visible.maxY - labelHeight)
        let x = max(visible.minX, min(ring.minX, visible.maxX - width))
        let label = NSRect(x: x, y: y, width: width, height: labelHeight)
        let frame = ring.union(label).insetBy(dx: -margin, dy: -margin)
        func local(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        return (frame, local(ring), local(label))
    }

    private func makePanel() -> NSPanel? {
        if let panel { return panel }
        guard let appModel = ApplicationLifetime.shared.appModel else { return nil }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.sharingType = .readOnly
        let host = NSHostingView(rootView: AgentMarkView(model: model).environment(appModel))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

@MainActor
@Observable
private final class AgentMarkModel {
    var name = ""
    var text = ""
    var nameFont = ShellType.appKit(ShellType.labelSize)
    var textFont = ShellType.appKit(ShellType.labelSize, weight: .semibold)
    var ring = CGRect.zero
    var label = CGRect.zero
    var size = CGSize.zero
}

private struct AgentMarkView: View {
    let model: AgentMarkModel
    @FacePreference(HazeColor.storageKey) private var hazeRaw = HazeColor.defaultValue.rawValue

    var body: some View {
        FacePreferences(keys: [HazeColor.storageKey]) { preferenceContent }
    }

    @ViewBuilder private var preferenceContent: some View {
        let haze = HazeColor(stored: hazeRaw)
        let ring = RoundedRectangle(cornerRadius: min(10, min(model.ring.width, model.ring.height) / 2), style: .continuous)
        ZStack(alignment: .topLeading) {
            ring
                .stroke(haze.base, lineWidth: 2.5)
                .shadow(color: haze.base.opacity(0.6), radius: 5)
                .frame(width: model.ring.width, height: model.ring.height)
                .offset(x: model.ring.minX, y: model.ring.minY)
            HStack(spacing: 6) {
                if !model.name.isEmpty { Text(model.name).font(Font(model.nameFont as CTFont)) }
                Text(model.text).font(Font(model.textFont as CTFont))
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, NativeAgentSpacing.md)
            .frame(width: model.label.width, height: model.label.height)
            .background(Color(nsColor: haze.control(dark: true, labelled: true)), in: Capsule())
            .offset(x: model.label.minX, y: model.label.minY)
        }
        .frame(width: model.size.width, height: model.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
