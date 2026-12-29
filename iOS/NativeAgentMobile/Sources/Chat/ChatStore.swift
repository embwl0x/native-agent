import Foundation
import Observation
import UIKit
import NativeAgentShared
// Blueprint: | `ChatStore.swift` | The open conversation on this phone: which one it is, and the parts of the one saved record of what the user wrote here |

@MainActor
@Observable
final class ChatStore {
    static let shared = ChatStore()

    var isSwitchingSession = false
    var errorBanner: String?

    func dismissErrorBanner() {
        errorBanner = nil
    }
    @ObservationIgnored var sharedInboxRequested = false
    @ObservationIgnored var sharedPlacesWaiting: Set<String> = []
    @ObservationIgnored var sharedInboxImportTask: Task<Void, Never>?
    var outgoing: [OutgoingSend] = [] {
        didSet {
            heldChanged()
            scheduleQueuedSendDrain()
        }
    }
    var unsentSpeech: [UnsentSpeech] = [] {
        didSet { heldChanged() }
    }
    var draftMembership = 0
    @ObservationIgnored var drafts: [ChatDraft] = [] {
        didSet {
            if drafts.count != oldValue.count { draftMembership += 1 }
            heldChanged()
        }
    }
    @ObservationIgnored var speakingDrafts: [(id: UUID, draft: ChatDraft)] = [] {
        didSet { heldChanged() }
    }
    var draftReloads = 0
    @ObservationIgnored var releasedIDs: [String] = [] {
        didSet { heldChanged() }
    }
    @ObservationIgnored var importedShares: [String] = [] {
        didSet { heldChanged() }
    }
    @ObservationIgnored let heldFile: ChatHeldFile
    @ObservationIgnored var installingHeld = false
    @ObservationIgnored var heldSaveScheduled = false
    var isRestored = false
    var restorationFailure: String?
    let defaults: UserDefaults
    private(set) var selectedSessionID: String?
    private(set) var locallyCreatedSessionID: String?
    private(set) var firstSessionID: String?

    private static let locallyCreatedSessionIDKey = "NativeAgentMobile.locallyCreatedChatSessionID"
    private static let firstSessionIDKey = "NativeAgentMobile.firstChatSessionID"
    var sessionSwitchGeneration: UInt64 = 0
    @ObservationIgnored var restorationTask: Task<Void, Never>?

    var onReply: ((ChatMessage) -> Void)?
    @ObservationIgnored weak var voiceLine: VoiceLine?
    @ObservationIgnored var onPairingLeft: (() -> Void)?
    @ObservationIgnored var ownRuns: [String: Bool] = [:]
    var readingMarks: [ReadingMark] = [] {
        didSet { heldChanged() }
    }

    func finishedReading(_ answer: String, in place: ReadingPlace) {
        if let index = readingMarks.firstIndex(where: { $0.place == place && $0.cut.answer == answer }) {
            readingMarks.remove(at: index)
        }
    }

    func stoppedReading(_ cut: HeardTo, in place: ReadingPlace, pending: Bool = true) {
        guard let position = cut.position else { return }
        finishedReading(cut.answer, in: place)
        if pending, let index = readingMarks.firstIndex(where: { $0.place == place && $0.pending }) { readingMarks[index].pending = false }
        readingMarks.append(ReadingMark(place: place, cut: cut.at(nil), position: position, pending: pending))
    }

    var sendProgress: [UUID: Int] = [:]
    var inFlightSends: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var cloudRest: (until: Date, wake: Task<Void, Never>)?
    @ObservationIgnored var drainScheduled = false
    @ObservationIgnored var waitingForRepairRead: String?
    @ObservationIgnored var requestingStop: Set<String> = []
    var isLoadingHistory = false
    static weak var visibleStore: ChatStore?
    static var inFront: String? {
        didSet { if oldValue != inFront { PhoneHand.shared.visibilityChanged() } }
    }

    nonisolated static let nilQueueSessionKey = "__nativeagent_main_session__"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        heldFile = ChatHeldFile(defaults: defaults)
        selectedSessionID = nil
        locallyCreatedSessionID = Self.cleanSessionID(defaults.string(forKey: Self.locallyCreatedSessionIDKey))
        firstSessionID = Self.cleanSessionID(defaults.string(forKey: Self.firstSessionIDKey))
        isSwitchingSession = true
        restore()
    }

    nonisolated static func cleanSessionID(_ value: String?) -> String? {
        value.trimmedNonEmpty
    }

    func queueSessionKey(_ sessionID: String?) -> String {
        Self.cleanSessionID(sessionID) ?? Self.nilQueueSessionKey
    }

    func setSelectedSessionID(_ value: String?) {
        let next = Self.cleanSessionID(value)
        if let next { _ = ConversationShelf.shared.room(next) }
        guard selectedSessionID != next else { return }
        ConversationShelf.shared.latest()
        selectedSessionID = next
        if let next, sharedPlacesWaiting.contains(next) { importSharedItems() }
    }

    func markLocallyCreatedSession(_ value: String) {
        guard let clean = Self.cleanSessionID(value) else { return }
        locallyCreatedSessionID = clean
        defaults.set(clean, forKey: Self.locallyCreatedSessionIDKey)
    }

    func markFirstSession(_ value: String) {
        firstSessionID = value
        defaults.set(value, forKey: Self.firstSessionIDKey)
    }

    func forgetLocallyCreatedSession() {
        locallyCreatedSessionID = nil
        defaults.removeObject(forKey: Self.locallyCreatedSessionIDKey)
    }

    func forgetFirstSession() {
        firstSessionID = nil
        defaults.removeObject(forKey: Self.firstSessionIDKey)
    }

    func acknowledgePublishedSessions(_ sessionIDs: Set<String>) {
        if let locallyCreatedSessionID, sessionIDs.contains(locallyCreatedSessionID) { forgetLocallyCreatedSession() }
        if let firstSessionID, sessionIDs.contains(firstSessionID), mainConversation != nil { forgetFirstSession() }
    }
}
