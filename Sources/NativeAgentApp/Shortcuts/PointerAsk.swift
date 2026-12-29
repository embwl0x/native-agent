import AppKit
import BodyRuntime
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import Observation
// Blueprint: | `PointerAsk.swift` | `PointerAsk`: the user's global "What is this?" shortcut, on or off in Settings: the words selected in the app under the pointer, or what stands under it with a picture of that spot, go into the hand of the open conversation with the question ready to send or type over (`AppDelegate.handOver`), and nothing is sent; `refused` holds the keys macOS would not register |

@MainActor
@Observable
@safe final class PointerAsk {
    static let shared = PointerAsk()
    static let storageKey = "nativeagent.whatIsThisShortcut"
    static let defaultShortcut = "⌃⌥⌘W"
    static let question = "What is this?"
    private static let off = "off"

    private(set) var refused: String?
    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var toldTaken: Set<String> = []
    @ObservationIgnored private var asking = false

    static var isOn: Bool { saved.lowercased() != off }
    private static var saved: String { UserDefaults.standard.string(forKey: storageKey) ?? defaultShortcut }

    private init() {}

    func attach(appModel: AppModel) {
        guard self.appModel == nil else { return }
        self.appModel = appModel
        applyShortcut()
    }

    func setOn(_ on: Bool) {
        if on != Self.isOn {
            if on { UserDefaults.standard.removeObject(forKey: Self.storageKey) }
            else { UserDefaults.standard.set(Self.off, forKey: Self.storageKey) }
        }
        applyShortcut()
    }

    func applyShortcut() {
        if let hotKeyRef = unsafe hotKeyRef { unsafe UnregisterEventHotKey(hotKeyRef) }
        unsafe hotKeyRef = nil
        refused = nil
        guard Self.isOn else { return }
        let saved = Self.saved
        guard let parsed = Self.parse(saved) else {
            refused = saved
            ModuleLog.app("[WhatIsThis] %@ is not a shortcut this Mac can register", saved)
            return
        }
        var ref: EventHotKeyRef?
        let status = unsafe AppHotKey.pointer.register(parsed.key, modifiers: parsed.modifiers, into: &ref)
        guard status == noErr, let ref = unsafe ref else {
            refused = saved
            ModuleLog.app("[WhatIsThis] %@ could not be registered: %d", saved, status)
            if toldTaken.insert(saved).inserted {
                NativeAgentNotifications.post(
                    title: "\(saved) is taken",
                    body: "Another app already uses \(saved), so it can't ask \"What is this?\"."
                )
            }
            return
        }
        unsafe hotKeyRef = ref
    }

    func ask() {
        guard unsafe hotKeyRef != nil, let appModel, !asking else { return }
        let point = SystemMacPointerPositionSource().currentPosition()
        asking = true
        Task { @MainActor in
            defer { self.asking = false }
            switch await MacPointerSight.read(at: point, dataRoot: appModel.engine.dataRoot) {
            case .failure(let refusal): self.notice(appModel, title: Self.question, refusal.notice)
            case .success(let sight):
                var handed = HandOver(thing: Self.thing(sight), asking: Self.question)
                handed.subject = sight.subject
                var gap = sight.cropGap
                if let crop = sight.crop {
                    do {
                        let picture = try await MacChatFiles.shared.keepScreen(crop.data, pointer: crop.pointer, root: appModel.engine.dataRoot)
                        handed.pictures = [picture]
                    } catch { gap = "I couldn’t keep the picture of that spot. " + error.localizedDescription }
                }
                AppDelegate.handOver(handed)
                if let gap { self.notice(appModel, title: "No picture came along", gap) }
            }
        }
    }

    private func notice(_ appModel: AppModel, title: String, _ body: String) {
        appModel.statusText = "\(title): \(body)"
        NativeAgentNotifications.post(title: title, body: body)
    }

    private static func thing(_ sight: MacPointerSight) -> InHand {
        let app = sight.app ?? "another app"
        let source = InHand.Source(app: app, bundle: sight.bundle, window: sight.window)
        if let words = sight.selection { return InHand(.words, line: words, message: "", words: words, from: source) }
        let said = [sight.element?.title, sight.element?.value].compactMap { $0 }.filter { !$0.allSatisfy(\.isWhitespace) }
        let role = sight.element.map { $0.role.hasPrefix("AX") ? String($0.role.dropFirst(2)) : $0.role }
        let place = "At screen (\(Int(sight.x.rounded())), \(Int(sight.y.rounded())))"
        return InHand(.thing, line: said.first ?? "What's under your pointer in " + app, message: "",
                      words: ([role].compactMap { $0 } + said + [place]).joined(separator: "\n"), from: source)
    }

    static func parse(_ shortcut: String) -> (key: UInt32, modifiers: UInt32)? {
        var modifiers: UInt32 = 0
        var key: UInt32?
        for character in shortcut {
            switch character {
            case "⌃": modifiers |= UInt32(controlKey)
            case "⌥": modifiers |= UInt32(optionKey)
            case "⌘": modifiers |= UInt32(cmdKey)
            case "⇧": modifiers |= UInt32(shiftKey)
            default:
                guard key == nil, let upper = character.uppercased().first, let code = keyCodes[upper] else { return nil }
                key = UInt32(code)
            }
        }
        guard let key, modifiers != 0 else { return nil }
        return (key, modifiers)
    }

    private static let keyCodes: [Character: Int] = [
        "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E, "F": kVK_ANSI_F, "G": kVK_ANSI_G,
        "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L, "M": kVK_ANSI_M, "N": kVK_ANSI_N,
        "O": kVK_ANSI_O, "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T, "U": kVK_ANSI_U,
        "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X, "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
    ]
}
