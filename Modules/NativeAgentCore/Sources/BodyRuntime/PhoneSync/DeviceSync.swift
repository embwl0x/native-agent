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
        var changes: [String: Date] = [:]
        var receipts: [String: Date] = [:]
        var failure: (any Error)?
        for word in words {
            if let receipt = word.today { changes[receipt] = changes[receipt] ?? word.at }
            guard let event = word.event else { continue }
            if event.hasPrefix(KnownWord.piecePrefix) {
                receipts[event] = receipts[event] ?? word.at
                continue
            }
            do {
                guard let matter = try await forPerson.matter(phoneEvent: event),
                      matter.face?.from != ForPerson.answer,
                      try await relay.publishedItem(eventID: event.lowercased()) == matter.id else { continue }
                try await forPerson.know(matter.id, by: .opened, at: word.at)
            } catch { failure = error }
        }
        if !changes.isEmpty {
            do { try await owner.today.sawChanges(changes) }
            catch { failure = error }
        }
        if !receipts.isEmpty {
            try await sawPieces(receipts, forPerson: forPerson)
        }
        if let failure { throw failure }
    }

    private nonisolated func sawPieces(_ receipts: [String: Date], forPerson: ForPerson) async throws {
        let keys = Set(receipts.keys)
        var failure: (any Error)?
        for item in try await DeskStore(dataRoot: dataRoot).liveState().items where item.isPursuit {
            do {
                guard let piece = try await TodaySource.Piece.finished(item, root: dataRoot, matching: keys),
                      let at = receipts[piece.key] else { continue }
                try await forPerson.sawPiece(piece.matter, at: at)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    nonisolated func phoneDrew(_ drawn: ZoneDevice.Drawn) async throws -> Bool {
        try await ForPerson.at(dataRoot).saw(telling: drawn.message, in: drawn.session, ended: drawn.ended, at: drawn.at)
    }

    nonisolated var cognition: NativeCognitionRuntime? { mind() }

    nonisolated func evaluateNeedsUser(items: [DeskItem], excluding: Set<String>) async {
        do { try await needsUser.evaluate(items: items, excluding: excluding) }
        catch {
            let failure = "Desk questions remain owed: \(error.localizedDescription)"
            await MainActor.run { self.engine.syncError = failure }
        }
    }
}
