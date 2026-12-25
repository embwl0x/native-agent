import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `SettingsDock.swift` | Draws the body's permission guide for as long as its call is open: under the System Settings window when it fits, else beside it, one step, and the grant-holding app as one tile to drag; never the key window, so the Window menu holds the same acts |

@MainActor
@Observable
final class SettingsDock {
    static let shared = SettingsDock()
    private static let widest: CGFloat = 520
    private static let beside: ClosedRange<CGFloat> = 240...360
    private static let gap = NativeAgentSpacing.sm
    fileprivate static let margin = NativeAgentSpacing.lg
    fileprivate private(set) var bundle: URL?
    fileprivate private(set) var arrow: String?
    private var panel: SettingsDockPanel?
    private var closed: ScopedWaiter?
    private var window: CGRect?
    private var height: CGFloat = 0

    func show(capability: String, bodyBundleURL: URL, window: CGRect?, appModel: AppModel) async {
        let closed = ScopedWaiter(), panel = SettingsDockPanel()
        let content = SettingsDockHost(rootView: SettingsDockCard(
            dock: self, slot: appModel.face.slot(.settings), capability: capability, bundle: bodyBundleURL,
            fit: { [weak self] in self?.height = $0; self?.place(self?.window) }))
        content.sizingOptions = []
        panel.contentView = content
        (self.panel, self.closed, bundle) = (panel, closed, bodyBundleURL)
        place(window)
        panel.orderFrontRegardless()
        await closed.park()
        if self.panel === panel { (self.panel, self.closed, bundle) = (nil, nil, nil) }
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NativeAgentMotion.windowFadeDuration
            panel.animator().alphaValue = 0
        }, completionHandler: ShotgunController.animationCompletion { panel.orderOut(nil) })
    }

    func close() { closed?.resume() }

    func place(_ window: CGRect?) {
        self.window = window
        guard let panel, let primary = NSScreen.screens.first else { return }
        let settings = window.map { NSRect(x: $0.minX, y: primary.frame.height - $0.maxY, width: $0.width, height: $0.height) }
        guard let visible = Self.screen(containing: settings)?.visibleFrame else { return }
        let around = settings ?? visible
        var card = NSRect(x: 0, y: visible.minY + Self.margin, width: min(Self.widest, around.width - 2 * Self.margin), height: height)
        card.origin.x = min(max(around.midX - card.width / 2, visible.minX), visible.maxX - card.width)
        var arrow: String?
        if let settings {
            card.origin.y = settings.minY - Self.gap - height
            arrow = "arrow.up"
            if card.minY < visible.minY {
                let left = settings.minX - visible.minX - Self.gap, right = visible.maxX - settings.maxX - Self.gap
                card.size.width = min(max(left, right, Self.beside.lowerBound), Self.beside.upperBound)
                let onRight = right >= max(left, Self.beside.lowerBound)
                card.origin.x = onRight ? settings.maxX + Self.gap : max(settings.minX - Self.gap - card.width, visible.minX)
                card.origin.y = min(max(settings.midY - height / 2, visible.minY), visible.maxY - height)
                arrow = onRight ? "arrow.left" : "arrow.right"
            }
        }
        if self.arrow != arrow { self.arrow = arrow }
        let frame = card.insetBy(dx: -Self.margin, dy: -Self.margin).integral
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private static func screen(containing frame: NSRect?) -> NSScreen? {
        guard let frame else { return NSScreen.main ?? NSScreen.screens.first }
        return NSScreen.screens.max { lhs, rhs in
            area(lhs.frame.intersection(frame)) < area(rhs.frame.intersection(frame))
        } ?? NSScreen.main
    }

    private static func area(_ rect: NSRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}

struct SettingsDockMenu: View {
    var body: some View {
        if let bundle = SettingsDock.shared.bundle {
            Button("Show \(bundle.deletingPathExtension().lastPathComponent) in Finder") { NSWorkspace.shared.activateFileViewerSelecting([bundle]) }
            Button("Close the permission guide") { SettingsDock.shared.close() }
        }
    }
}

private final class SettingsDockPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class SettingsDockHost: NSHostingView<SettingsDockCard> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct SettingsDockCard: View {
    let dock: SettingsDock
    let slot: FaceSlot
    let capability: String
    let bundle: URL
    let fit: @MainActor (CGFloat) -> Void
    @State private var shown: PermissionSettingsFace.Dock?
    @State private var beckons = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reading = slot.select("permissions.dock:\(capability)", as: SettingsFace.self) { $0?.permissions.docks[capability] }
        var line = AttributedString(shown?.line ?? "")
        if let highlight = shown?.highlight, let range = line.range(of: highlight) { line[range].foregroundColor = NativeAgentShell.needsYou }
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            HStack(spacing: NativeAgentSpacing.md) {
                if let step = shown?.step { mark(step) }
                Text(line)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShellCloseGlyph(label: "Close the guide", action: dock.close)
            }
            if shown?.step == .drag { AppDragTile(bundle: bundle) }
        }
        .padding(NativeAgentLayout.cardPadding)
        .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.plate, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { fit($0) }
        .motionArrival()
        .padding(SettingsDock.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: reading, initial: true) { _, reading in
            guard let reading else { return }
            if reading.line != shown?.line { AccessibilityNotification.Announcement(reading.line).post() }
            shown = reading
        }
    }

    @ViewBuilder private func mark(_ step: PermissionSettingsFace.Dock.Step) -> some View {
        switch step {
        case .drag, .turnOn:
            if let arrow = dock.arrow {
                Image(systemName: arrow)
                    .font(ShellType.title)
                    .foregroundStyle(NativeAgentShell.needsYou)
                    .offset(y: beckons ? -NativeAgentSpacing.xs : 0)
                    .animation(reduceMotion ? nil : NativeAgentMotion.beckon, value: beckons)
                    .onAppear { beckons = !reduceMotion }
                    .accessibilityHidden(true)
            }
        case .allowed:
            Image(systemName: "checkmark.circle.fill")
                .font(ShellType.title)
                .foregroundStyle(ShellInk.calm)
                .motionArrival(from: NativeAgentMotion.markScale, curve: NativeAgentMotion.popCurve)
                .accessibilityHidden(true)
        case .notice: EmptyView()
        }
    }
}

private struct AppDragTile: View {
    let bundle: URL

    var body: some View {
        let name = bundle.deletingPathExtension().lastPathComponent
        let icon = NSWorkspace.shared.icon(forFile: bundle.path)
        HStack(spacing: NativeAgentSpacing.sm) {
            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
            Text(name).font(ShellType.labelMedium).foregroundStyle(ShellInk.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(.vertical, NativeAgentSpacing.sm)
        .shellControlSurface()
        .overlay { AppDragSource(bundle: bundle, icon: icon) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityHint("Drag it into the list, or press to show it in Finder")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { NSWorkspace.shared.activateFileViewerSelecting([bundle]) }
    }
}

private struct AppDragSource: NSViewRepresentable {
    let bundle: URL
    let icon: NSImage
    func makeNSView(context: Context) -> AppDragView { AppDragView(bundle: bundle, icon: icon) }
    func updateNSView(_ nsView: AppDragView, context: Context) {}
}

private final class AppDragView: NSView, NSDraggingSource {
    private static let lifted: CGFloat = 32
    private let bundle: URL
    private let icon: NSImage
    private var pressStart: NSPoint?

    init(bundle: URL, icon: NSImage) {
        self.bundle = bundle
        self.icon = icon
        super.init(frame: .zero)
        toolTip = "Drag into the list"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.openHand.set() }

    override func mouseDown(with event: NSEvent) {
        pressStart = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressStart, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        pressStart = nil
        let item = NSDraggingItem(pasteboardWriter: bundle as NSURL)
        let hand = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: hand.x - Self.lifted / 2, y: hand.y - Self.lifted / 2, width: Self.lifted, height: Self.lifted), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        pressStart = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
