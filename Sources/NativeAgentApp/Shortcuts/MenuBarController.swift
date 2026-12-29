import SwiftUI
import AppKit
import Carbon.HIToolbox
import NativeAgentShared
import Observation

// Blueprint: | `MenuBarController.swift` | `GlobalHotkey`: One Carbon handler for the three global shortcuts and one press from summon to push-to-talk |

@MainActor
@Observable
@safe final class GlobalHotkey {
    static let shared = GlobalHotkey()
    static let keys = "⌘⇧J"
    private(set) var refused: String?
    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var press: Press?
    @ObservationIgnored var onVoiceStart: (() -> Void)?
    @ObservationIgnored var onVoiceEnd: (() -> Void)?
    @ObservationIgnored var onVoiceCancel: (() -> Void)?
    @ObservationIgnored var onOpenWindow: (() -> Void)?

    private enum Press {
        case waiting(Task<Void, Never>)
        case talking
    }

    func setEnabled(_ enabled: Bool) {
        refused = nil
        if !enabled {
            guard let hotKeyRef = unsafe hotKeyRef else { return }
            unsafe UnregisterEventHotKey(hotKeyRef)
            unsafe self.hotKeyRef = nil
            if case .waiting(let task)? = press { task.cancel() }
            press = nil
            onVoiceCancel?()
            return
        }
        guard unsafe hotKeyRef == nil else { return }
        let status = unsafe AppHotKey.summon.register(38, modifiers: UInt32(cmdKey | shiftKey), into: &hotKeyRef)
        guard status == noErr, unsafe hotKeyRef != nil else {
            refused = Self.keys
            ModuleLog.app("[GlobalHotkey] Registration failed: %d", status)
            return
        }
        ModuleLog.app("[GlobalHotkey] Registered %@ global hotkey", Self.keys)
    }

    fileprivate func handle(pressed: Bool) {
        guard unsafe hotKeyRef != nil else { return }
        if pressed {
            guard press == nil else { return }
            press = .waiting(Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                self.press = .talking
                self.onVoiceStart?()
            })
        } else if let press {
            self.press = nil
            switch press {
            case .waiting(let task):
                task.cancel()
                onOpenWindow?()
            case .talking: onVoiceEnd?()
            }
        }
    }
}

enum AppHotKey: UInt32, Sendable {
    case summon = 1, shotgun, pointer
    @MainActor private static var handler: EventHandlerRef?

    private var signature: FourCharCode {
        switch self {
        case .summon: fourCharCode("NASP")
        case .shotgun: fourCharCode("NASG")
        case .pointer: fourCharCode("NAWI")
        }
    }

    @MainActor func register(_ key: UInt32, modifiers: UInt32, into ref: inout EventHotKeyRef?) -> OSStatus {
        let target = unsafe GetApplicationEventTarget()
        if unsafe Self.handler == nil {
            var events = [
                EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
            ]
            let status = unsafe InstallEventHandler(target, { _, event, _ -> OSStatus in
                guard let event = unsafe event, let id = unsafe hotKeyID(of: event), let key = AppHotKey(rawValue: id.id), key.signature == id.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let pressed = unsafe GetEventKind(event) == UInt32(kEventHotKeyPressed)
                guard pressed || key == .summon else { return OSStatus(eventNotHandledErr) }
                Task { @MainActor in
                    switch key {
                    case .summon: GlobalHotkey.shared.handle(pressed: pressed)
                    case .shotgun: ShotgunController.shared.toggle()
                    case .pointer: PointerAsk.shared.ask()
                    }
                }
                return noErr
            }, 2, &events, nil, &Self.handler)
            guard status == noErr else { return status }
        }
        return unsafe RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: signature, id: rawValue), target, 0, &ref)
    }
}

private func hotKeyID(of event: EventRef) -> EventHotKeyID? {
    var id = EventHotKeyID()
    let status = unsafe GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &id
    )
    return status == noErr ? id : nil
}

private func fourCharCode(_ string: String) -> FourCharCode {
    var result: FourCharCode = 0
    for byte in string.utf8 {
        result = (result << 8) | FourCharCode(byte)
    }
    return result
}
