import DeskCore
import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `PhonesLooking.swift` | Which phones are looking, and at which conversation: one fact per device from its own signed word, set by looking, cleared by its leaving and ended by time elapsed on this Mac when no word comes; a removed phone is not looking. It holds a ring for what stands there, proves nothing seen, and says when the conversations in front change. It also keeps when the user last touched a phone: a message sent there, or a look that began, moved or ended |

final class PhonesLooking: Sendable {
    struct DidChange: BodySignal {}

    private struct Word {
        let at: Date
        let until: ContinuousClock.Instant
        let isLooking: Bool
        let conversation: String?
        let session: String?

        var isRecent: Bool { .now < until }
    }

    private struct State {
        var words: [String: Word] = [:]
        var removed: Set<String> = []
        var ends: [String: Task<Void, Never>] = [:]
        var told: Set<String> = []
        var touched: Date?
        var returned: Date?
        var toldReturn: Date?
        var toldTouch: Date?

        var shown: Set<String> { Set(words.compactMap { isLooking($0.key) ? $0.value.conversation : nil }) }

        func isLooking(_ device: String) -> Bool {
            guard let word = words[device], word.isLooking, word.isRecent else { return false }
            return !removed.contains(device)
        }
    }

    private let state = Mutex(State())

    var isAny: Bool {
        state.withLock { state in state.words.keys.contains { state.isLooking($0) } }
    }

    func isLooking(_ device: String) -> Bool { state.withLock { $0.isLooking(device) } }

    func isLatest(_ device: String, at: Date) -> Bool { state.withLock { $0.words[device]?.at == at } }

    func openSession(_ device: String) -> String? {
        state.withLock { $0.isLooking(device) ? $0.words[device]?.session : nil }
    }

    func isShowing(_ conversation: String) -> Bool {
        state.withLock { $0.shown.contains(conversation) }
    }

    func isShowing(_ conversation: String, on device: String) -> Bool {
        state.withLock { $0.isLooking(device) && $0.words[device]?.conversation == conversation }
    }

    var returned: Date? { state.withLock { $0.returned } }
    var touched: Date? { state.withLock { $0.touched } }

    func hear(_ device: String, isLooking: Bool, conversation: String?, session: String?, isPress: Bool, at: Date) -> Bool {
        state.withLock { state in
            let last = state.words[device], wasLooking = state.isLooking(device)
            guard at > last?.at ?? .distantPast else { return false }
            if isPress || last.map({ $0.isLooking != isLooking || $0.conversation != conversation }) == true {
                state.touched = max(state.touched ?? at, at)
            }
            let remaining = max(0, NAPhoneForegroundPresence.window - max(0, Date().timeIntervalSince(at)))
            let until = ContinuousClock.now.advanced(by: .seconds(remaining))
            state.words[device] = Word(at: at, until: until, isLooking: isLooking, conversation: conversation, session: session)
            state.ends.removeValue(forKey: device)?.cancel()
            if state.isLooking(device) {
                if !wasLooking { state.returned = max(state.returned ?? at, at) }
                state.ends[device] = Task { [weak self] in
                    do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
                    self?.tell()
                }
            }
            return !wasLooking && state.isLooking(device)
        }
    }

    func know(_ phones: [PairedPhoneStore.Phone]) {
        let removed = Set(phones.filter { $0.status == .removed }.map(\.id))
        state.withLock { $0.removed = removed }
        tell()
    }

    func forget() {
        state.withLock { state in
            state.words = [:]
            state.ends.values.forEach { $0.cancel() }
            state.ends = [:]
            state.touched = nil
            state.returned = nil
        }
        tell()
    }

    func tell() {
        let isNew = state.withLock { state in
            let shown = state.shown
            defer { (state.told, state.toldTouch, state.toldReturn) = (shown, state.touched, state.returned) }
            return shown != state.told || state.touched != state.toldTouch || state.returned != state.toldReturn
        }
        if isNew { NotificationCenter.default.post(DidChange()) }
    }
}
