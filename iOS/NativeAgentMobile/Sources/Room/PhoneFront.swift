import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneFront.swift` | What only the thing in front draws, the conversation or whatever is open over it: the agent's asks for this phone, short words from the app, and going where an alert or a card leads |

extension View {
    func phoneFront(_ id: UUID?) -> some View { modifier(PhoneFront(id: id)) }
}

private struct PhoneFront: ViewModifier {
    let id: UUID?
    private let room = PhoneRoom.shared

    func body(content: Content) -> some View {
        content
            .background {
                if room.covering == id { PhoneFrontDoor() }
            }
            .overlay(alignment: .top) {
                if room.covering == id { iOSSystemToastBar(center: SystemToastCenter.shared) }
            }
    }
}

private struct PhoneFrontDoor: View {
    private let destinations = PhoneDestinations.shared
    private let requests = PhoneRequests.shared
    private let chat = ChatStore.shared

    var body: some View {
        Color.clear
            .modifier(PhoneAsks())
            .alert("Phone request", isPresented: Binding(
                get: { requests.errorMessage != nil },
                set: { if !$0 { requests.errorMessage = nil } }
            )) { Button("OK") { requests.errorMessage = nil } }
            message: { Text(requests.errorMessage ?? "") }
            .onChange(of: destinations.move, initial: true) { _, move in
                if let move { PhoneRoom.shared.follow(move) }
            }
            .onChange(of: destinations.pending == nil ? nil : chat.shownSessionID) { _, session in
                if let move = destinations.move, let session, move.step == .chat(session, message: nil) { destinations.arrived(move.id) }
            }
            .onChange(of: chat.selectedSessionID) { left, session in
                if let pending = destinations.pending, let left, pending.conversation == left { destinations.arrived(pending.id) }
            }
            .task(id: destinations.pending?.id) { await destinations.read() }
            .accessibilityHidden(true)
    }
}
