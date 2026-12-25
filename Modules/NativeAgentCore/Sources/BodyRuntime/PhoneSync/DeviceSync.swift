import Foundation
import DeskCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeviceSync.swift` | Canonical-root phone runtime composition, Desk attention delivery and what a phone and this Mac tell each other the user knows. |

@MainActor
public final class DeviceSync {
    nonisolated let storage = DeviceSyncStorage()
    public nonisolated let dataRoot: URL
    nonisolated let liveTurns = ChatLiveTap()
    nonisolated let phonesLooking = PhonesLooking()
    private nonisolated let rootEngine: NativeAgentEngine.Reference
    nonisolated var owner: NativeAgentEngine {
        get throws { try rootEngine.resolve() }
    }
    private nonisolated let mind: @Sendable () -> NativeCognitionRuntime?
    nonisolated let mindChanges: @Sendable () -> AsyncStream<NativeCognitionRuntimeChange>
    public nonisolated let apns = APNSSender()
    nonisolated let needsUser: DeskNeedsUser

    public lazy var bridge = iCloudBridge(sync: self)
    lazy var zone = ZoneHand(sync: self)
    public lazy var engine = MacSyncEngine(sync: self)
    public lazy var relay = MacSyncMobileNotificationRelay(sync: self)
    public lazy var pairedPhones = PairedPhoneStore(url: dataRoot.appendingPathComponent("paired_phones.json"), storage: storage)

    nonisolated init(dataRoot: URL, engine: NativeAgentEngine.Reference, mind: @escaping @Sendable () -> NativeCognitionRuntime?,
                            mindChanges: @escaping @Sendable () -> AsyncStream<NativeCognitionRuntimeChange>) {
        self.dataRoot = dataRoot
        self.rootEngine = engine
        self.mind = mind
        self.mindChanges = mindChanges
        self.needsUser = DeskNeedsUser(dataRoot: dataRoot)
    }

    public nonisolated func isShowing(_ conversation: String) -> Bool { phonesLooking.isShowing(conversation) }
    public nonisolated var phoneReturned: Date? { phonesLooking.returned }
    public nonisolated var phoneTouched: Date? { phonesLooking.touched }

    public func tellPhone(_ words: [KnownWord]) async throws {
        _ = try await bridge.sendChatMessage(text: KnownWord.letter(words), metadata: ["kind": KnownWord.messageKind])
    }

    nonisolated func phoneKnows(_ words: [KnownWord]) async throws {
        let forPerson = ForPerson.at(dataRoot)
        var receipts: [String: Date] = [:]
        for word in words {
            guard let event = word.event else { continue }
            if event.hasPrefix(KnownWord.piecePrefix) {
                receipts[event] = receipts[event] ?? word.at
                continue
            }
            guard let matter = try await forPerson.matter(phoneEvent: event),
                  matter.face?.from != ForPerson.answer,
                  try await relay.publishedItem(eventID: event.lowercased()) == matter.id else { continue }
            try await forPerson.know(matter.id, by: .opened, at: word.at)
        }
        guard !receipts.isEmpty else { return }
        let keys = Set(receipts.keys)
        for item in try await DeskStore(dataRoot: dataRoot).liveState().items where item.isPursuit {
            guard let piece = try await TodaySource.Piece.finished(item, root: dataRoot, matching: keys),
                  let at = receipts[piece.key] else { continue }
            try await forPerson.sawPiece(piece.matter, at: at)
        }
    }

    nonisolated func phoneDrew(_ drawn: ZoneDevice.Drawn) async throws -> Bool {
        try await ForPerson.at(dataRoot).saw(telling: drawn.message, in: drawn.session, ended: drawn.ended, at: drawn.at)
    }

    nonisolated var cognition: NativeCognitionRuntime? { mind() }

    nonisolated func evaluateNeedsUser(items: [DeskItem]) async {
        do { try await needsUser.evaluate(items: items) }
        catch {
            let failure = "Desk questions remain owed: \(error.localizedDescription)"
            await MainActor.run { self.engine.syncError = failure }
        }
    }
}
