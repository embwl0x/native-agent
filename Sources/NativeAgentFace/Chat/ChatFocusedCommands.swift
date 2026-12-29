import AppKit
import SwiftUI

// Blueprint: | `ChatFocusedCommands.swift` | The Chat menu and its keys act on the chat in the window that has the keyboard, the full window, the HUD or a detached chat alike: each shown chat holds its acts for its window, and the menu follows its conversation, whether it can stop and the next answer announced to VoiceOver |

struct ChatFocusedCommandActions {
    let send: () -> Void
    var stop: (() -> Void)?
    let attach: () -> Void
    let toggleVoice: () -> Void
    let focusComposer: () -> Void
    let session: String
    let transcript: TranscriptDocumentHandle
}

@MainActor
@Observable
final class ChatCommandSeat {
    static let shared = ChatCommandSeat()
    private(set) var session: String?
    var isTaken: Bool { session != nil }
    private(set) var stops = false
    @ObservationIgnored private var held: [ObjectIdentifier: (owner: ObjectIdentifier, actions: ChatFocusedCommandActions)] = [:]
    @ObservationIgnored private var watches: [any NSObjectProtocol] = []

    private init() {
        watches = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ChatCommandSeat.shared.read() }
            }
        }
    }

    var actions: ChatFocusedCommandActions? {
        var window = NSApp.keyWindow
        while let at = window {
            if held[ObjectIdentifier(at)] != nil { return exposed(in: at) }
            guard at.sheetParent == nil else { return nil }
            window = at.parent
        }
        return nil
    }

    func hold(_ actions: ChatFocusedCommandActions?, of owner: ObjectIdentifier, in window: NSWindow) {
        let key = ObjectIdentifier(window)
        if let actions { held[key] = (owner, actions) } else if held[key]?.owner == owner { held[key] = nil }
        read()
    }

    func exposed(in window: NSWindow) -> ChatFocusedCommandActions? {
        guard window.attachedSheet == nil, let actions = held[ObjectIdentifier(window)]?.actions,
              actions.transcript.controller?.isExposed != false else { return nil }
        return actions
    }

    func read() {
        let now = actions
        if session != now?.session { session = now?.session }
        if stops != (now?.stop != nil) { stops = now?.stop != nil }
    }
}

private struct ChatCommandHold: NSViewRepresentable {
    let actions: ChatFocusedCommandActions?

    func makeNSView(context: Context) -> Holder { Holder() }
    func updateNSView(_ view: Holder, context: Context) { view.actions = context.environment.isEnabled ? actions : nil }
    static func dismantleNSView(_ view: Holder, coordinator: ()) { view.actions = nil }

    final class Holder: NSView {
        var actions: ChatFocusedCommandActions? { didSet { hold(actions) } }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow window: NSWindow?) {
            if window !== self.window { hold(nil) }
            super.viewWillMove(toWindow: window)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hold(actions)
        }

        private func hold(_ actions: ChatFocusedCommandActions?) {
            guard let window else { return }
            ChatCommandSeat.shared.hold(actions, of: ObjectIdentifier(self), in: window)
        }
    }
}

extension View {
    func chatCommands(_ actions: ChatFocusedCommandActions?) -> some View {
        background { ChatCommandHold(actions: actions).accessibilityHidden(true) }
    }
}

struct ChatFocusedCommands: Commands {
    private let seat = ChatCommandSeat.shared
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some Commands {
        CommandMenu("Chat") {
            Button("Send Message", action: { seat.actions?.send() })
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!seat.isTaken)
            Button("Stop", action: { seat.actions?.stop?() })
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!seat.stops)
            Button("Add Attachment…", action: { seat.actions?.attach() })
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!seat.isTaken)
            Button("Toggle Voice Input", action: { seat.actions?.toggleVoice() })
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!seat.isTaken)
            Button("Focus Composer", action: { seat.actions?.focusComposer() })
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!seat.isTaken)
            Divider()
            if voiceOver, let session = seat.session, let message = Aloud.answers.next(in: session) {
                Button("Go to New Answer") {
                    guard let actions = seat.actions, actions.session == session else { return }
                    actions.transcript.reveal(TranscriptReveal(session: session, message: message, readAnswer: true))
                }
            }
            Button("Find in Conversation…", action: { seat.actions?.transcript.find.open() })
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!seat.isTaken)
            Button("Find Next", action: { seat.actions?.transcript.find.step(.older) })
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!seat.isTaken)
            Button("Find Previous", action: { seat.actions?.transcript.find.step(.newer) })
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!seat.isTaken)
            Button("Use Selection for Find", action: { seat.actions?.transcript.find.useSelection() })
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!seat.isTaken)
            Divider()
            Button("See Conversation from Above", action: { seat.actions?.transcript.above.toggle() })
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .disabled(!seat.isTaken)
        }
    }
}
