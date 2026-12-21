import AppKit
import BodyRuntime
import Carbon.HIToolbox
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `PointerAsk.swift` | `PointerAsk`: the user's global "What is this?" shortcut; asks the agent about what is under the pointer, with a picture of that spot |

@MainActor
final class PointerAsk {
    static let shared = PointerAsk()
    static let storageKey = "nativeagent.whatIsThisShortcut"
    static let defaultShortcut = "⌃⌥⌘W"

    private weak var appModel: AppModel?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var toldTaken: Set<String> = []
    private var asking = false

    private init() {}

    func attach(appModel: AppModel) {
        guard self.appModel == nil else { return }
        self.appModel = appModel
        applyShortcut()
    }

    func applyShortcut() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        if hotKeyHandler == nil {
            var pressed = EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, _ -> OSStatus in
                    guard let event, let id = hotKeyID(of: event),
                          id.signature == fourCharCode("NAWI"), id.id == 3
                    else { return OSStatus(eventNotHandledErr) }
                    Task { @MainActor in PointerAsk.shared.ask() }
                    return noErr
                },
                1,
                &pressed,
                nil,
                &hotKeyHandler
            )
        }
        let saved = UserDefaults.standard.string(forKey: Self.storageKey) ?? Self.defaultShortcut
        guard saved.lowercased() != "off" else { return }
        guard let parsed = Self.parse(saved) else {
            ModuleLog.app("[WhatIsThis] %@ is not a shortcut this Mac can register", saved)
            return
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(parsed.key, parsed.modifiers, EventHotKeyID(signature: fourCharCode("NAWI"), id: 3),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            ModuleLog.app("[WhatIsThis] %@ could not be registered: %d", saved, status)
            if toldTaken.insert(saved).inserted {
                NativeAgentNotifications.post(
                    title: "\(saved) is taken",
                    body: "Another app already uses \(saved), so it can't ask \"What is this?\"."
                )
            }
            return
        }
        hotKeyRef = ref
    }

    func ask() {
        guard let appModel, !asking else { return }
        let engine = appModel.engine
        let session = engine.selectedConversationID
        let unsentTitle = "What is this? was not sent"
        guard !session.isEmpty else {
            notice(appModel, title: unsentTitle, "Choose a conversation before asking.")
            return
        }
        asking = true
        Task { @MainActor in
            defer { self.asking = false }
            switch await MacPointerSight.read(dataRoot: engine.dataRoot) {
            case .failure(let refusal):
                self.notice(appModel, title: unsentTitle, refusal.notice)
            case .success(let sight):
                let attachments = sight.crop.map { crop in
                    [FaceAttachment(id: UUID().uuidString, name: crop.name, mimeType: crop.mime,
                                    byteCount: crop.data.count, resource: nil, bytes: crop.data)]
                } ?? []
                do {
                    let reply = try await engine.faceActs.handle(.send(.init(session: session, text: Self.words(sight),
                        attachments: attachments, expectedSelection: session, options: .init(hideUserBubble: false))))
                    switch reply {
                    case .accepted, .committed:
                        if let gap = sight.cropGap { self.notice(appModel, title: "Asked without a picture", gap) }
                        if case .committed(let result) = reply, let failure = result.publicationFailure {
                            self.notice(appModel, title: "What is this? was sent", failure.message)
                        }
                    case .refused(let failure), .failed(let failure): throw failure
                    default:
                        self.notice(appModel, title: unsentTitle, "The question was not accepted.")
                    }
                } catch {
                    self.notice(appModel, title: unsentTitle, error.localizedDescription)
                }
            }
        }
    }

    private func notice(_ appModel: AppModel, title: String, _ body: String) {
        appModel.statusText = "\(title): \(body)"
        NativeAgentNotifications.post(title: title, body: body)
    }

    static func words(_ sight: MacPointerSight) -> String {
        var place = "Under my pointer in \(sight.app ?? "an app")"
        if let element = sight.element {
            let role = element.role.hasPrefix("AX") ? String(element.role.dropFirst(2)) : element.role
            place += ": \(role)" + (element.title.map { " \"\($0)\"" } ?? "") + (element.value.map { ", value \"\($0)\"" } ?? "")
        }
        place += " at screen (\(Int(sight.x.rounded())), \(Int(sight.y.rounded())))."
        if let gap = sight.cropGap { place += " " + gap }
        return "What is this? (\(place))"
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
