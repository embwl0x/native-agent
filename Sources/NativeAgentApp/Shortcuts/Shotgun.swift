import AppKit
import BodyRuntime
import Carbon.HIToolbox
import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
// Blueprint: | `Shotgun.swift` | Body-owned global Shotgun shortcut and actual motor-event forwarding to the only window |

extension ShotgunShortcut {
    var carbonModifiers: UInt32? {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .controlOptionSpace: UInt32(controlKey | optionKey)
        case .shiftCommandSpace: UInt32(shiftKey | cmdKey)
        case .off: nil
        }
    }

    static var current: ShotgunShortcut? {
        guard let saved = UserDefaults.standard.object(forKey: storageKey) else { return defaultValue }
        guard let raw = saved as? String else { return nil }
        return Self(rawValue: raw)
    }
}

@MainActor
@Observable
@safe final class ShotgunController {
    static let shared = ShotgunController()
    static let enabledKey = ShotgunPreference.enabledKey
    private(set) var shortcutTaken: ShotgunShortcut?
    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var toldTaken: Set<ShotgunShortcut> = []

    private init() {}

    func attach(appModel: AppModel) {
        guard self.appModel == nil else { return }
        self.appModel = appModel
        applyShortcut()
        Task { await Self.observeMotor() }
    }

    func toggle() {
        guard unsafe hotKeyRef != nil, let acts = appModel?.engine.faceActs else { return }
        Task {
            if await acts.hasRenderer { forward(.toggleShotgun) }
            else { AppDelegate.requestFaceWindowIfInstalled(destination: .chat) }
        }
    }

    private func forward(_ call: FaceCall) {
        guard let appModel else { return }
        Task {
            do {
                switch try await appModel.engine.faceActs.call(call) {
                case .acknowledged: break
                case .failed(let failure), .refused(let failure): throw failure
                case .cancelled: throw CancellationError()
                default: throw FaceWireError.invalidFeedOrder
                }
            } catch is CancellationError {
            } catch {
                appModel.setFailureStatus(error, action: "forward Shotgun to the window")
                NativeAgentNotifications.post(title: "Shotgun did not open", body: error.localizedDescription)
            }
        }
    }

    @concurrent private static func observeMotor() async {
        PersonOnlyWindows.observeAgent(motor: {
            Task { @MainActor in ShotgunController.shared.handsMoved() }
        })
    }

    private func handsMoved() {
        guard let acts = appModel?.engine.faceActs else { return }
        Task { if await acts.hasRenderer { forward(.agentHandsMoved(driver: nil)) } }
    }

    func setShortcut(_ shortcut: ShotgunShortcut) throws {
        if UserDefaults.standard.object(forKey: ShotgunShortcut.storageKey) as? String != shortcut.rawValue {
            UserDefaults.standard.set(shortcut.rawValue, forKey: ShotgunShortcut.storageKey)
        }
        applyShortcut()
        if shortcutTaken != nil {
            throw QuietSettingError.unavailable("""
                Saved \(shortcut.title), but macOS could not register it. Choose another Shotgun shortcut in Settings; View → Show \
                Shotgun remains available.
                """)
        }
    }

    func applyShortcut() {
        if let hotKeyRef = unsafe hotKeyRef { unsafe UnregisterEventHotKey(hotKeyRef) }
        unsafe hotKeyRef = nil
        shortcutTaken = nil
        guard let shortcut = ShotgunShortcut.current else { return }
        guard let modifiers = shortcut.carbonModifiers else { return }
        var ref: EventHotKeyRef?
        let status = unsafe AppHotKey.shotgun.register(UInt32(kVK_Space), modifiers: modifiers, into: &ref)
        guard status == noErr, let ref = unsafe ref else {
            shortcutTaken = shortcut
            ModuleLog.app("[Shotgun] %@ could not be registered: %d", shortcut.title, status)
            if toldTaken.insert(shortcut).inserted {
                NativeAgentNotifications.post(
                    title: "\(shortcut.title) is taken",
                    body: "Another app already uses \(shortcut.title), so it can't show Shotgun. Pick another in Settings, or use View ▸ Show Shotgun."
                )
            }
            return
        }
        unsafe hotKeyRef = ref
    }

}
