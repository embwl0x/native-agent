import ActivityKit
import Foundation
// Blueprint: | `VoiceActivity.swift` | One phone voice Live Activity from admission to dismissal, with ordered changes and an end bound to that activity alone |

@MainActor
final class VoiceActivity {
    typealias State = PhoneVoiceAttributes.ContentState
    private typealias Live = Activity<PhoneVoiceAttributes>

    static let lost = "The Live Activity closed before I could send your words."
    private let live: Live
    private var disappeared = false
    private var endedHere = false
    private var current: State
    private var renewal: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var writing: Task<Void, Never>?

    var line: String { live.attributes.line }
    var isPresent: Bool { !endedHere && !disappeared && Self.present(live.activityState) }
    var allowsDelivery: Bool { endedHere || isPresent }

    init?(agentName: String, state: State, required: Bool) throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if !required { return nil }
            throw VoicePressUnheard(reason: "I need Live Activities to talk from here. Turn them on for NativeAgent in Settings.")
        }
        current = state
        let attributes = PhoneVoiceAttributes(line: UUID().uuidString, agentName: agentName)
        do {
            live = try Live.request(attributes: attributes, content: Self.content(state), pushType: nil)
        } catch {
            throw VoicePressUnheard(reason: "I couldn't open the Live Activity. \(error.localizedDescription)")
        }
        guard live.activityState == .active else {
            end()
            throw VoicePressUnheard(reason: "The Live Activity didn't become active, so I couldn't open the microphone.")
        }
    }

    nonisolated private static func present(_ state: ActivityState) -> Bool {
        state == .active || state == .stale
    }

    nonisolated static func permitsRecording(line: String) -> Bool {
        Live.activities.contains { $0.attributes.line == line && present($0.activityState) }
    }

    func watch(_ onLoss: @escaping @MainActor () -> Void) {
        renewal = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.isPresent else { return }
                publish(current)
            }
        }
        let updates = live.activityStateUpdates.makeAsyncIterator()
        watcher = Task {
            if isPresent {
                while let state = await updates.next() {
                    guard !Task.isCancelled else { return }
                    if !Self.present(state) { break }
                }
            }
            guard !Task.isCancelled else { return }
            renewal?.cancel()
            disappeared = true
            onLoss()
        }
    }

    func show(_ state: State) {
        guard current != state else { return }
        current = state
        publish(state)
    }

    private func publish(_ state: State) {
        let earlier = writing
        writing = Task { [line] in
            await earlier?.value
            await Self.publish(state, on: line)
        }
    }

    func end() {
        endedHere = isPresent
        watcher?.cancel()
        renewal?.cancel()
        let earlier = writing
        Task { [line] in
            await BackgroundTime.hold("End voice activity") {
                await earlier?.value
                await Self.publish(nil, on: line)
            }
        }
    }

    static func endLeftOver() {
        let left = Live.activities.map(\.attributes.line)
        Task { for line in left { await publish(nil, on: line) } }
    }

    nonisolated private static func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: .now.addingTimeInterval(120))
    }

    @concurrent nonisolated private static func publish(_ state: State?, on line: String) async {
        for activity in Live.activities where activity.attributes.line == line {
            if let state { await activity.update(content(state)) }
            else { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
