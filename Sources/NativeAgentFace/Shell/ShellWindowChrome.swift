import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `ShellWindowChrome.swift` | `ShellWindowChrome`, `ShellFrame`, `WindowFrame`: chrome, kept frames, split layout, keyboard order |

@MainActor
private protocol ShellWindowSizing: AnyObject {
    var sizingOptions: NSHostingSizingOptions { get set }
}

extension NSHostingView: ShellWindowSizing {}

struct ShellWindowChrome: NSViewRepresentable {
    static let minimumSize = NSSize(width: 820, height: 560)

    func makeNSView(context: Context) -> ChromeView { ChromeView() }

    func updateNSView(_ view: ChromeView, context: Context) {
        DispatchQueue.main.async { Self.apply(to: view) }
    }

    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                if let self { ShellWindowChrome.apply(to: self) }
            }
        }
    }

    static func apply(to view: NSView) {
        guard let window = view.window else { return }
        var ancestor = view.superview
        while let current = ancestor {
            if let host = current as? any ShellWindowSizing, !host.sizingOptions.isEmpty {
                host.sizingOptions = []
            }
            ancestor = current.superview
        }
        if window.contentMinSize != minimumSize { window.contentMinSize = minimumSize }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar?.isVisible = false
        window.isMovableByWindowBackground = false
    }
}


@MainActor
final class WindowFrame {
    private(set) weak var window: NSWindow?
    let restored: Bool
    private let name: String
    private var observers: [NSObjectProtocol] = []

    private var zoomedKey: String { name + ".zoomed" }
    private var unzoomedKey: String { name + ".unzoomed" }
    private var fullScreenKey: String { name + ".fullScreen" }

    init(_ window: NSWindow, name: String, formerName: String? = nil) {
        self.window = window
        self.name = name
        let defaults = UserDefaults.standard
        if let formerName, defaults.string(forKey: Self.key(name)) == nil, let former = defaults.string(forKey: Self.key(formerName)) {
            defaults.set(former, forKey: Self.key(name))
        }
        for other in NSApp.windows where other !== window && other.frameAutosaveName == name { other.setFrameAutosaveName("") }
        restored = window.setFrameUsingName(name)
        window.setFrameAutosaveName(name)
        if let formerName { defaults.removeObject(forKey: Self.key(formerName)) }
        if restored {
            let zoomed = defaults.bool(forKey: zoomedKey)
            let unzoomed = zoomed ? defaults.string(forKey: unzoomedKey) : nil
            if let unzoomed { window.setFrame(from: unzoomed) }
            Self.fit(window)
            if unzoomed != nil, !window.isZoomed { window.zoom(nil) }
            window.saveFrame(usingName: name)
        }
        let fullScreenKey = fullScreenKey
        observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak window] _ in
                guard let window else { return }
                MainActor.assumeIsolated { WindowFrame.fit(window) }
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
                UserDefaults.standard.set(true, forKey: fullScreenKey)
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
                UserDefaults.standard.set(false, forKey: fullScreenKey)
            },
        ] + [NSWindow.didResizeNotification, NSWindow.didMoveNotification].map { change in
            NotificationCenter.default.addObserver(forName: change, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.recordZoom() }
            }
        }
        if defaults.bool(forKey: fullScreenKey), !window.styleMask.contains(.fullScreen) {
            WindowSuccession.shared.whenSeated { [weak window] in window?.toggleFullScreen(nil) }
        }
    }

    private static func key(_ name: String) -> String { "NSWindow Frame " + name }

    static func keptSize(_ name: String) -> CGSize? {
        let sides = UserDefaults.standard.string(forKey: key(name))?.split(separator: " ").compactMap { Double($0) } ?? []
        return sides.count >= 4 ? CGSize(width: sides[2], height: sides[3]) : nil
    }

    private func recordZoom() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let zoomed = window.isZoomed
        UserDefaults.standard.set(zoomed, forKey: zoomedKey)
        if !zoomed { UserDefaults.standard.set(window.frameDescriptor, forKey: unzoomedKey) }
    }

    func end() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    static func fit(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        let frame = onScreen(window.frame)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    nonisolated static func fit(_ frame: NSRect, in room: NSRect) -> NSRect {
        let width = min(frame.width, room.width), height = min(frame.height, room.height)
        return NSRect(x: max(room.minX, min(frame.minX, room.maxX - width)),
                      y: max(room.minY, min(frame.maxY, room.maxY) - height), width: width, height: height)
    }

    static func onScreen(_ frame: NSRect) -> NSRect {
        let usable = NSScreen.screens.map(\.visibleFrame).filter { $0.width > 1 && $0.height > 1 }
        guard !usable.contains(where: { $0.contains(frame) }) else { return frame }
        func overlap(_ screen: NSRect) -> CGFloat {
            let shared = frame.intersection(screen)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        func distance(_ screen: NSRect) -> CGFloat {
            let dx = max(screen.minX - frame.midX, 0, frame.midX - screen.maxX)
            let dy = max(screen.minY - frame.midY, 0, frame.midY - screen.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
        guard let target = usable.min(by: { a, b in
            overlap(a) != overlap(b) ? overlap(a) > overlap(b) : distance(a) < distance(b)
        }) else { return frame }
        return fit(frame, in: target)
    }
}

struct MainWindowFrame: NSViewRepresentable {
    static let autosaveName = "NativeAgent.MainWindow"
    private static let formerName = ApplicationLifetime.mainSceneID
    static var openingSize: CGSize {
        let size = WindowFrame.keptSize(autosaveName) ?? CGSize(width: 1280, height: 860)
        guard let screen = NSScreen.main else { return size }
        return WindowFrame.fit(NSRect(origin: .zero, size: size), in: screen.visibleFrame).size
    }

    func makeNSView(context: Context) -> Keeper { Keeper() }
    func updateNSView(_ view: Keeper, context: Context) {}
    static func dismantleNSView(_ view: Keeper, coordinator: ()) { view.detach() }

    final class Keeper: NSView {
        private var kept: WindowFrame?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { WindowSuccession.shared.veil(window) }
            DispatchQueue.main.async { [weak self] in self?.keep() }
        }

        private func keep() {
            guard let window, window !== kept?.window else { return }
            detach()
            kept = WindowFrame(window, name: MainWindowFrame.autosaveName, formerName: MainWindowFrame.formerName)
            if kept?.restored == false { WindowFrame.fit(window) }
            HUDController.shared.mainWindowArrived(window)
            if let model = ApplicationLifetime.shared.appModel { WindowSuccession.shared.arrived(window, model: model) }
        }

        func detach() {
            kept?.end()
            kept = nil
        }
    }
}

struct ShellFrame<Sidebar: View, Detail: View>: View {
    @State private var keyboardOrder = ShellKeyboardOrder()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        HStack(spacing: 0) {
            sidebar().focusSection()
            detail().focusSection()
        }
        .background {
            ShellSheet().contentShape(Rectangle()).gesture(WindowDragGesture())
                .overlay { WindowHaze() }
                .overlay { if reduceTransparency && shellLampUnderContent { ShellLamp() } }
        }
        .overlay { if reduceTransparency && !shellLampUnderContent { ShellLamp() } }
        .moodTintWindow()
        .tint(NativeAgentShell.text)
        .environment(\.shellKeyboardOrder, keyboardOrder)
    }
}

@MainActor
final class ShellKeyboardOrder {
    enum Region: Int { case rail, receipt, composer, stop, send }
    struct Destination {
        var id: UUID
        var region: Region
        var y: CGFloat
        var enabled: Bool
        var focus: () -> Void
    }
    var destinations: [UUID: Destination] = [:]
    private var enteredReceiptsFromComposer = false

    var ordered: [Destination] {
        destinations.values.filter(\.enabled).sorted {
            if $0.region != $1.region { return $0.region.rawValue < $1.region.rawValue }
            return $0.region == .receipt ? $0.y > $1.y : $0.y < $1.y
        }
    }

    @discardableResult
    func move(from id: UUID, backwards: Bool) -> Bool {
        let order = ordered
        guard NSApp.isFullKeyboardAccessEnabled,
              order.contains(where: { $0.region == .composer }),
              let index = order.firstIndex(where: { $0.id == id }) else { return false }
        let current = order[index]
        if backwards || current.region == .rail || current.region.rawValue > Region.composer.rawValue {
            enteredReceiptsFromComposer = false
        }
        let target: Destination
        if !backwards, current.region == .composer,
           let receipt = order.first(where: { $0.region == .receipt }) {
            enteredReceiptsFromComposer = true
            target = receipt
        } else if backwards, index == 0, current.region == .rail,
                  let composer = order.first(where: { $0.region == .composer }) {
            target = composer
        } else if !backwards, enteredReceiptsFromComposer, current.region == .receipt,
                  index + 1 < order.count, order[index + 1].region == .composer,
                  let next = order.first(where: { $0.region.rawValue > Region.composer.rawValue }) {
            target = next
        } else if !backwards, enteredReceiptsFromComposer, current.region == .receipt,
                  index + 1 < order.count, order[index + 1].region == .composer,
                  let rail = order.first(where: { $0.region == .rail }) {
            target = rail
        } else {
            target = order[(index + (backwards ? order.count - 1 : 1)) % order.count]
        }
        if target.region != .receipt { enteredReceiptsFromComposer = false }
        target.focus()
        return true
    }
}

extension EnvironmentValues {
    @Entry var shellKeyboardOrder: ShellKeyboardOrder? = nil
}

private struct ShellKeyboardTarget: ViewModifier {
    @Environment(\.shellKeyboardOrder) private var order
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var id = UUID()
    let region: ShellKeyboardOrder.Region
    var composerFocused: Bool = false
    var draft: ChatComposerDraft?
    var focusComposer: (() -> Void)?
    var tabInto: ((Bool) -> Bool)?
    var suggestionKey: ((UInt16) -> Bool)?
    var onPaste: (([NSItemProvider]) -> Void)?

    func body(content: Content) -> some View {
        Group {
            if region == .composer, let draft {
                content.background {
                    ComposerKeys(draft: draft, active: enabled && composerFocused, move: { backwards in
                        if tabInto?(backwards) == true { return true }
                        return order?.move(from: id, backwards: backwards) ?? false
                    }, suggestionKey: suggestionKey, onPaste: onPaste, focus: enabled ? focusComposer : nil)
                }
            } else {
                content.focused($focused)
                    .focusEffectDisabled(region == .rail)
                    .overlay { if region == .rail, focused { ShellRailFocusRing() } }
                    .onKeyPress(keys: [.tab, .backTab]) { press in
                        guard !press.modifiers.contains(.option) else { return .ignored }
                        return order?.move(from: id, backwards: press.modifiers.contains(.shift)) == true
                            ? .handled : .ignored
                    }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midY } action: {
            register(y: $0)
        }
        .onAppear { register() }
        .onChange(of: enabled) { register() }
        .onDisappear { order?.destinations.removeValue(forKey: id) }
    }

    private func register(y: CGFloat? = nil) {
        guard let order else { return }
        let position = y ?? order.destinations[id]?.y ?? 0
        order.destinations[id] = .init(id: id, region: region, y: position, enabled: enabled) {
            if let focusComposer { focusComposer() } else { focused = true }
        }
    }
}

extension View {
    @MainActor @ViewBuilder
    func buttonFocusable() -> some View {
        if NSApp.isFullKeyboardAccessEnabled { self } else { focusable() }
    }

    func shellKeyboardTarget(_ region: ShellKeyboardOrder.Region) -> some View {
        modifier(ShellKeyboardTarget(region: region))
    }

    func shellComposerKeyboardTarget(
        _ draft: ChatComposerDraft,
        isFocused: Bool,
        focus: @escaping () -> Void,
        tabInto: ((Bool) -> Bool)? = nil,
        suggestionKey: ((UInt16) -> Bool)? = nil,
        onPaste: (([NSItemProvider]) -> Void)? = nil
    ) -> some View {
        modifier(ShellKeyboardTarget(
            region: .composer,
            composerFocused: isFocused,
            draft: draft,
            focusComposer: focus,
            tabInto: tabInto,
            suggestionKey: suggestionKey,
            onPaste: onPaste
        ))
    }
}

var shellLampUnderContent: Bool {
    #if DEBUG
    return ProcessInfo.processInfo.environment["SHELL_LAMP_UNDER"] == "1"
    #else
    return false
    #endif
}
