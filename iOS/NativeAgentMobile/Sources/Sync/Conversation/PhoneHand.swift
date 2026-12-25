import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `PhoneHand.swift` | The phone's hand on the conversation's zone: the store it holds for its pairing, one read at a time after its place, the Mac's letters handed over in turn, the agent's pages that came, what stands now, whose newer pages are fetched while the app is in front, and whether the zone is there at all; when it is not, the Mac's key is read again, since the key names the zone |

@MainActor
@Observable
final class PhoneHand {
    static let shared = PhoneHand()

    struct Hold: Sendable {
        let secret: Data
        let zone: String
        let store: ZoneStore
    }

    enum Standing: Sendable { case unknown, here, missing }

    private(set) var hold: Hold?
    private(set) var standing = Standing.unknown
    private(set) var cloudFull = false
    @ObservationIgnored private let writes = LatestRead()
    @ObservationIgnored private let visits = LatestRead()
    private(set) var now: ZoneNow?
    private(set) var wholeReads = 0
    @ObservationIgnored private var place: Data?
    @ObservationIgnored private var reading: (id: UUID, task: Task<Bool, any Error>)?
    @ObservationIgnored private var isAskedAgain = false
    @ObservationIgnored private var newsTaken = 0
    @ObservationIgnored private var watched: String?
    @ObservationIgnored private var letters: Task<Void, Never>?
    @ObservationIgnored private var owesLetters = false
    @ObservationIgnored var showing: Task<Void, any Error>?
    @ObservationIgnored var hasShownLooking = false
    @ObservationIgnored var pagesAsked: (at: Date, device: String, providers: Bool)?

    var macName: String? {
        guard let hold, hold.secret == iCloudBridge.shared.pairingSecretForPhoneRequests else { return nil }
        return now?.macName
    }

    func open(for secret: Data?) {
        guard hold?.secret != secret else { return }
        reading?.task.cancel()
        letters?.cancel()
        reading = nil
        letters = nil
        hold = nil
        now = nil
        hasShownLooking = false
        pagesAsked = nil
        place = nil
        visits.write { standing = .unknown }
        writes.write { cloudFull = false }
        watched = nil
        defer {
            ConversationShelf.shared.hold(hold)
            let sync = iCloudSyncEngine.shared
            sync.faces.open(hold, keptIn: sync.cloudKitSnapshotCacheDirectory(pairing: secret).appendingPathComponent("faces.json"))
        }
        guard let secret, secret.count == 32 else { return }
        let zone = ZoneName.zone(pairing: secret)
        do {
            let store = try ConversationHold.store(zone)
            if try store.note("since") == nil { try store.setNote("since", String(Date().timeIntervalSince1970)) }
            place = try store.place
            let held = Hold(secret: secret, zone: zone, store: store)
            hold = held
            takeStoredContact(held)
            now = try Self.now(held)
            Task.detached(priority: .utility) {
                try? ConversationHold.forget(allBut: zone)
                ConversationFiles.forget(allBut: zone)
            }
        } catch {
            NSLog("[PhoneHand] the conversation on this phone could not be opened: %@", error.localizedDescription)
        }
    }

    func road() throws -> (Hold, CloudKitDeviceTransport) {
        let pairing = iCloudBridge.shared.pairingStore
        guard pairing?.isRepairingConnection != true else { throw SyncError.busy("Connection repair is in progress.") }
        guard let secret = pairing?.iCloudPairingSecret else { throw BridgeError.missingPairingSecret }
        open(for: secret)
        guard let hold else { throw SyncError.persistence("This iPhone couldn't open the conversation it holds.") }
        guard let transport = iCloudBridge.shared.deviceTransport else { throw BridgeError.containerUnavailable }
        return (hold, transport)
    }

    func isCurrent(_ held: Hold) -> Bool { hold?.store === held.store }

    var isWhole: Bool { (try? hold?.store.isWhole) == true }

    @discardableResult
    func read() async throws -> Bool {
        if let reading {
            isAskedAgain = true
            return try await reading.task.value
        }
        let id = UUID()
        let task = Task {
            defer { if reading?.id == id { reading = nil } }
            return try await readThrough()
        }
        reading = (id, task)
        return try await task.value
    }

    private func readThrough() async throws -> Bool {
        let before = newsTaken
        repeat {
            isAskedAgain = false
            let (held, transport) = try road(), began = Date()
            let visit = visits.begin()
            defer { visits.retire(visit) }
            takeWhatTheExtensionRead(held)
            do {
                try await ConversationHold.read(held.zone, into: held.store, through: transport) { [weak self] in await self?.take($0, held) }
            } catch ZoneFailure.missing {
                visits.publish(visit) { stand(.missing) }
                throw ZoneFailure.missing
            }
            guard isCurrent(held) else { throw CancellationError() }
            visits.publish(visit) { stand(.here) }
            watch(held, transport)
            if try held.store.isWhole {
                wholeReads += 1
                await PhonePlaces.shared.settle(held, readFrom: began)
            }
        } while isAskedAgain
        return newsTaken != before
    }

    private func takeWhatTheExtensionRead(_ held: Hold) {
        guard let now = try? held.store.place, now != place else { return }
        place = now
        takeStoredContact(held)
        newsTaken += 1
        ConversationShelf.shared.changedEverywhere()
        iCloudSyncEngine.shared.faces.take()
        takeNow(held)
        takeLetters()
    }

    private func takeStoredContact(_ held: Hold) {
        Task {
            let bridge = iCloudBridge.shared
            let after = bridge.lastMacConfirmationAt ?? .distantPast
            if let at = try? await held.store.latestMacContact(after: after, secret: held.secret), isCurrent(held) {
                bridge.recordMacConfirmation(at: at)
            }
        }
    }

    private static func now(_ held: Hold) throws -> ZoneNow? {
        guard let thing = try held.store.thing(ZoneName.now), thing.pen == .agent, thing.isSealed(with: held.secret) else { return nil }
        return try thing.read(ZoneNow.self)
    }

    private func takeNow(_ held: Hold) {
        let next: ZoneNow?
        do { next = try Self.now(held) }
        catch { return NSLog("[PhoneHand] what stands now could not be read: %@", error.localizedDescription) }
        guard next != now else { return }
        let hasNewPages = next?.pages != now?.pages
        now = next
        if let ask = pagesAsked, let answered = next?.answered[ask.device], answered >= ask.at { pagesAsked = nil }
        if hasNewPages, Self.isInFront { Task { await iCloudBridge.shared.drainDeviceTransport() } }
    }

    private func take(_ news: ConversationHold.News, _ held: Hold) {
        guard isCurrent(held) else { return }
        let bridge = iCloudBridge.shared
        if let latest = news.latestFromMac, let at = latest.saved?.at,
           at > (bridge.lastMacConfirmationAt ?? .distantPast), latest.isSealed(with: held.secret) {
            bridge.recordMacConfirmation(at: at)
        }
        if let pending = PhoneDestinations.shared.pending, let session = pending.conversation, let message = pending.message,
           news.deleted.contains(ZoneName.message(MobileTranscriptRow.key(message), in: session)) {
            PhoneDestinations.shared.arrived(pending.id)
            SystemToastCenter.shared.push(info: "That answer is no longer in this conversation.")
        }
        let readElsewhere = news.began != place
        if readElsewhere { takeStoredContact(held) }
        place = news.place
        if news.isAnew || readElsewhere {
            ConversationShelf.shared.changedEverywhere()
            iCloudSyncEngine.shared.faces.take()
        } else {
            ConversationShelf.shared.take(news)
            if !news.pages.isEmpty { iCloudSyncEngine.shared.faces.take(news.pages) }
        }
        if !news.isEmpty { newsTaken += 1 }
        if news.hasNow || news.isAnew || readElsewhere { takeNow(held) }
        if news.hasLetters || readElsewhere { takeLetters() }
    }

    func writing<T: Sendable>(_ held: Hold, _ write: @MainActor () async throws -> T) async throws -> T {
        guard isCurrent(held) else { throw CancellationError() }
        let ticket = writes.begin(), visit = visits.begin()
        defer { writes.retire(ticket); visits.retire(visit) }
        do {
            let result = try await write()
            writes.publish(ticket) { if cloudFull { cloudFull = false } }
            return result
        } catch DeviceSyncError.quotaExceeded {
            writes.publish(ticket) { cloudFull = true }
            throw DeviceSyncError.quotaExceeded
        } catch ZoneFailure.missing {
            visits.publish(visit) { stand(.missing) }
            throw ZoneFailure.missing
        }
    }

    private func stand(_ next: Standing) {
        let changed = standing != next
        if changed { standing = next }
        if next == .here, changed || ChatStore.shared.outgoing.contains(where: { $0.stopped?.cause == .conversation }) {
            ChatStore.shared.outgoingCauseEnded(.conversation)
        }
        guard changed else { return }
        if next == .missing {
            Task { await PhonePlaces.shared.lettersAreGone() }
            Task { await iCloudBridge.shared.readMacPairingKey() }
        }
        ChatStore.shared.scheduleQueuedSendDrain()
    }

    private func watch(_ held: Hold, _ transport: CloudKitDeviceTransport) {
        guard watched != held.zone else { return }
        watched = held.zone
        Task {
            let registered = await transport.registerPush([.messages], pairing: held.secret)
            guard isCurrent(held) else { return }
            PhoneAlerts.shared.note(registered)
            if registered[.messages]?.failure != nil { watched = nil }
        }
    }

    func takeLetters() {
        owesLetters = true
        guard letters == nil, let hold, let transport = iCloudBridge.shared.deviceTransport else { return }
        letters = Task {
            defer { if isCurrent(hold) { letters = nil } }
            while owesLetters, isCurrent(hold), !Task.isCancelled {
                owesLetters = false
                let batch: [ZoneThing]
                do { batch = try await Self.pendingLetters(hold) }
                catch {
                    NSLog("[PhoneHand] letters could not be read: %@", error.localizedDescription)
                    continue
                }
                for letter in batch {
                    guard isCurrent(hold), !Task.isCancelled else { return }
                    do {
                        let message = try await ZoneLetter.message(in: letter, through: transport, zone: hold.zone)
                        guard isCurrent(hold), !Task.isCancelled else { return }
                        guard try hold.store.thing(letter.name)?.seal == letter.seal else { continue }
                        if let message {
                            guard await iCloudBridge.shared.take(message) else { continue }
                        } else if (try? letter.read(BridgeMessage.self))?.metadata?["kind"] == PhoneRequest.messageKind { continue }
                        guard isCurrent(hold) else { return }
                        try hold.store.handled(letter: letter.name, stays: message?.metadata?["kind"] == PhoneRequest.messageKind)
                    } catch { NSLog("[PhoneHand] letter %@ waits: %@", letter.name, error.localizedDescription) }
                }
            }
        }
    }

    @concurrent
    private static func pendingLetters(_ hold: Hold) async throws -> [ZoneThing] {
        let since = ((try hold.store.note("since")).flatMap(Double.init) ?? 0) - 600
        return try hold.store.letters(pen: .agent).filter { letter in
            guard !Task.isCancelled else { return false }
            if letter.isSealed(with: hold.secret),
               letter.at.timeIntervalSince1970 >= since || (try? letter.read(BridgeMessage.self))?.metadata?["kind"] == PhoneRequest.messageKind {
                return true
            }
            do { try hold.store.handled(letter: letter.name) }
            catch { NSLog("[PhoneHand] letter %@ could not be retired: %@", letter.name, error.localizedDescription) }
            return false
        }
    }
}
