import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `WindowSuccession.swift` | `WindowSuccession`: one window taking over from another, one way whoever ended the last body: a new window whose app's earlier window still stands is an accessory, laid behind it at the same frame, and once its own first frame has been drawn it asks the old one to land its files and go, waits for its process to end, and only then has the seat (`seated`): the unsent words and sends, the Dock icon, the keyboard if the old one was in front, and after that the body; with no window standing it has the seat from the start. What the old one leaves beside its files: the place its main window was at and whether the small chat had the keys |

@MainActor @Observable
final class WindowSuccession {
    static let shared = WindowSuccession()
    private static let placeKey = "NativeAgent.MainWindow.place"
    private static let chatKeysKey = "NativeAgent.HUD.chatHadKeys"

    @ObservationIgnored private let standing: [WindowProcess]
    @ObservationIgnored private(set) var seated: Bool
    var place: String?
    let opensMain: Bool
    @ObservationIgnored private weak var main: NSWindow?
    @ObservationIgnored private let arrival = ScopedWaiter()
    @ObservationIgnored private var owed: [() -> Void] = []

    private init() {
        let standing = Bundle.main.executableURL.map { WindowProcess.standing(from: $0, under: getppid()) } ?? []
        self.standing = standing
        seated = standing.isEmpty
        let place = standing.isEmpty ? nil : UserDefaults.standard.string(forKey: Self.placeKey)
        self.place = place
        opensMain = place != nil || !FaceAppDelegate.comesQuietly
    }

    func whenSeated(_ work: @escaping () -> Void) {
        if seated { work() } else { owed.append(work) }
    }

    func isAt(_ place: String?) {
        guard seated else { return }
        UserDefaults.standard.set(place, forKey: Self.placeKey)
    }

    func veil(_ window: NSWindow) {
        if !seated { window.alphaValue = 0 }
    }

    func arrived(_ window: NSWindow, model: AppModel) {
        guard !seated else { return }
        main = window
        if model.facePreference(SimpleViewMode.key, as: String.self) != SimpleViewMode.hud {
            stand(window)
            window.alphaValue = 1
        }
        arrival.resume()
    }

    func stand(_ window: NSWindow) {
        if seated { window.orderFront(nil) }
        else if let old = windowBehindWhich(window) { window.order(.below, relativeTo: old) }
        else { window.orderBack(nil) }
    }

    private func windowBehindWhich(_ window: NSWindow) -> Int? {
        let pids = Set(standing.map(\.pid))
        let shown = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { info in
                guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid) else { return false }
                return info[kCGWindowLayer as String] as? Int == window.level.rawValue
            }
        let same = shown.first { info in
            let bounds = info[kCGWindowBounds as String] as? [String: Double]
            return bounds?["Width"] == Double(window.frame.width) && bounds?["Height"] == Double(window.frame.height)
        }
        return (same ?? shown.last)?[kCGWindowNumber as String] as? Int
    }

    func relieve(_ model: AppModel) async {
        guard !seated else { return }
        if opensMain { await arrival.park() }
        let hud = HUDController.shared
        if model.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.hud {
            for await isOn in Observations({ hud.isOn }) where isOn { break }
        }
        await ShellReach.rest()
        for window in NSApp.windows where window.isVisible { window.displayIfNeeded() }
        await ShellReach.rest()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let wasInFront = front == FaceAppDelegate.body || standing.contains { $0.pid == front }
        for window in standing { window.leave() }
        for window in standing { await window.gone() }
        take(model, inFront: wasInFront)
    }

    private func take(_ model: AppModel, inFront: Bool) {
        seated = true
        let defaults = UserDefaults.standard
        if let kept = defaults.string(forKey: Self.placeKey), main != nil { place = kept }
        model.picture.takeUp()
        let hud = HUDController.shared
        main?.alphaValue = 1
        if let main, !hud.isOn, main.setFrameUsingName(MainWindowFrame.autosaveName) { WindowFrame.fit(main) }
        NSApp.setActivationPolicy(.regular)
        if inFront {
            NSApp.activate()
            if hud.isOn {
                if defaults.bool(forKey: Self.chatKeysKey) { hud.showChat(focus: true) }
            } else { main?.makeKeyAndOrderFront(nil) }
        }
        let work = owed
        owed = []
        for piece in work { piece() }
    }

    func handOver() {
        guard seated else { return }
        UserDefaults.standard.set(HUDController.shared.panels[.chat]?.isKeyWindow == true, forKey: Self.chatKeysKey)
        guard let id = Bundle.main.bundleIdentifier,
              let next = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != .current }) else { return }
        NSApp.yieldActivation(to: next)
    }
}
