import Foundation
import NativeAgentShared
import Observation
import UIKit
import Synchronization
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
    @ObservationIgnored private var opening: (secret: Data?, task: Task<Void, Never>)?
    @ObservationIgnored private var reading: Read?
    @ObservationIgnored private var newsTaken = 0
    @ObservationIgnored private var wakes: [UUID: @Sendable () -> Void] = [:]
    @ObservationIgnored private var letters: Task<Void, Never>?
    @ObservationIgnored private var owesLetters = false
    @ObservationIgnored var showing: Task<Void, any Error>?
    @ObservationIgnored var hasShownLooking = false
    @ObservationIgnored var shownChat: String?
    @ObservationIgnored var tellingVisibility = false
    @ObservationIgnored var pagesAsked: (at: Date, device: String, providers: Bool)?

    var macName: String? {
        guard let hold, hold.secret == iCloudBridge.shared.pairingSecretForPhoneRequests else { return nil }
        return now?.macName
    }

    func open(for secret: Data?) {
        if let opening {
            guard opening.secret != secret else { return }
            opening.task.cancel()
        } else if hold?.secret == secret, secret != nil { return }
        reading?.task.cancel()
        letters?.cancel()
        reading = nil
        wakes.removeAll()
        letters = nil
        hold = nil
        now = nil
        hasShownLooking = false
        shownChat = nil
        pagesAsked = nil
        place = nil
        visits.write { standing = .unknown }
        writes.write { cloudFull = false }
        ConversationShelf.shared.hold(nil)
        let sync = iCloudSyncEngine.shared
        let faces = sync.cloudKitSnapshotCacheDirectory(pairing: secret).appendingPathComponent("faces.json")
        sync.faces.open(nil, keptIn: faces)
        let task = Task {
            defer { if !Task.isCancelled { opening = nil } }
            do {
                guard let saved = try await ConversationDatabase.shared.open(secret, selected: ChatStore.shared.selectedSessionID,
                        count: ConversationShelf.page, application: .shared),
                      !Task.isCancelled, sync.pairingStore?.iCloudPairingSecret == secret else { return }
                hold = saved.hold
                place = saved.place
                ConversationShelf.shared.hold(saved)
                sync.faces.open(saved.hold, keptIn: faces)
                takeStoredContact(saved.hold)
                now = saved.now
            } catch is CancellationError {
            } catch {
                NSLog("[PhoneHand] the conversation on this phone could not be opened: %@", error.localizedDescription)
            }
        }
        opening = (secret, task)
    }

    func road() async throws -> (Hold, CloudKitDeviceTransport) {
        let pairing = iCloudBridge.shared.pairingStore
        guard pairing?.isRepairingConnection != true else { throw SyncError.busy("Connection repair is in progress.") }
        guard let secret = pairing?.iCloudPairingSecret else { throw BridgeError.missingPairingSecret }
        open(for: secret)
        await opening?.task.value
        try Task.checkCancellation()
        guard secret == pairing?.iCloudPairingSecret, pairing?.isRepairingConnection != true else { throw CancellationError() }
        guard let hold, hold.secret == secret else { throw SyncError.persistence("This \(PhoneDevice.name) couldn't open the conversation it holds.") }
        guard let transport = iCloudBridge.shared.deviceTransport else { throw BridgeError.containerUnavailable }
        return (hold, transport)
    }

    func isCurrent(_ held: Hold) -> Bool { hold?.store === held.store }

    var isWhole: Bool { (try? hold?.store.isWhole) == true }

    private final class Read: Sendable {
        let task: Task<Bool, any Error>
        private let consumers = Mutex(1)

        init(_ task: Task<Bool, any Error>) { self.task = task }

        func join() -> Bool {
            consumers.withLock { count in
                guard count > 0 else { return false }
                count += 1
                return true
            }
        }

        func leave() {
            if consumers.withLock({ $0 -= 1; return $0 == 0 }) { task.cancel() }
        }
    }

    @discardableResult
    func read(onePage: Bool = false, fresh: Bool = true, applied: (@Sendable () -> Void)? = nil) async throws -> Bool {
        let earlier = fresh ? reading : nil
        let (held, transport) = try await road()
        let wake = applied.map { _ in UUID() }
        if let wake { wakes[wake] = applied }
        defer { if let wake { wakes[wake] = nil } }
        let before = newsTaken
        var first = true
        while true {
            try Task.checkCancellation()
            guard isCurrent(held) else { throw CancellationError() }
            let page: Read
            if let reading, reading.join() { page = reading }
            else {
                page = Read(Task { [first] in
                    defer { if !Task.isCancelled { reading = nil } }
                    return try await readPage(held, transport, newest: first)
                })
                reading = page
            }
            let more = try await withTaskCancellationHandler {
                try await page.task.value
            } onCancel: { page.leave() }
            try Task.checkCancellation()
            guard isCurrent(held) else { throw CancellationError() }
            if page !== earlier && (onePage || !more) { return newsTaken != before }
            first = onePage
        }
    }

    private func readPage(_ held: Hold, _ transport: CloudKitDeviceTransport, newest: Bool) async throws -> Bool {
        try Task.checkCancellation()
        iCloudBridge.shared.conversationReadBegan()
        let began = Date(), before = newsTaken
        let visit = visits.begin()
        defer { visits.retire(visit) }
        takeWhatTheExtensionRead(held)
        let more: Bool
        do {
            more = try await Self.fetch(held, transport, newest: newest) { [weak self] in self?.take($0, held) }
        } catch ZoneFailure.missing {
            visits.publish(visit) { stand(.missing) }
            throw ZoneFailure.missing
        }
        guard isCurrent(held) else { throw CancellationError() }
        try Task.checkCancellation()
        visits.publish(visit) { stand(.here) }
        if !more {
            wholeReads += 1
            if (before != newsTaken || !newest), ChatStore.shared.outgoing.contains(where: { $0.reached == .marked }) {
                ChatStore.shared.settleOutgoing()
            }
            await PhonePlaces.shared.settle(held, readFrom: began)
        }
        return more
    }

    @concurrent
    private static func fetch(_ held: Hold, _ transport: CloudKitDeviceTransport, newest: Bool,
                              take: @MainActor @Sendable (ConversationHold.News) -> Void) async throws -> Bool {
        let store = held.store, zone = held.zone
        try Task.checkCancellation()
        let whole = try store.isWhole, start = try store.place
        if !whole, newest || start == nil { try await readNewest(held, transport, from: start, take: take) }
        try Task.checkCancellation()
        let page: ZoneRead
        do { page = try await transport.readZone(zone, after: start) }
        catch ZoneFailure.placeExpired {
            try Task.checkCancellation()
            guard let start else { throw ZoneFailure.placeExpired }
            try store.forgetPlace(start)
            return true
        }
        try Task.checkCancellation()
        if newest, whole, page.more { try await readNewest(held, transport, from: start, take: take) }
        try Task.checkCancellation()
        guard try store.keep(page.light, from: start) else { return true }
        await take(.init(page, from: start, isAnew: start == nil || !whole && !page.more))
        return page.more
    }

    private nonisolated static func readNewest(_ held: Hold, _ transport: CloudKitDeviceTransport, from place: Data?,
                                              take: @MainActor @Sendable (ConversationHold.News) -> Void) async throws {
        let store = held.store, zone = held.zone
        var read = try await ConversationHold.newestRows(zone, through: transport, seals: ConversationHold.newestSeals(store))
        try Task.checkCancellation()
        read.deleted = try read.deleted.filter { try store.thing($0) != nil }
        guard !read.changed.isEmpty || !read.deleted.isEmpty, try store.keep(read.light, from: place) else { return }
        await take(.init(read, from: place))
    }

    private func takeWhatTheExtensionRead(_ held: Hold) {
        guard let now = try? held.store.place, now != place else { return }
        place = now
        takeStoredContact(held)
        noteChange()
        ConversationShelf.shared.changedEverywhere()
        iCloudSyncEngine.shared.faces.take()
        takeNow(held)
        takeLetters()
    }

    private func noteChange() {
        newsTaken += 1
        for applied in wakes.values { applied() }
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

    nonisolated static func now(_ held: Hold) throws -> ZoneNow? {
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
        if hasNewPages { iCloudBridge.shared.pagesChanged(held.secret) }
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
        if !news.isEmpty { noteChange() }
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
        if next == .here, PhoneAlerts.shared.failed.contains(.messages) {
            Task { await iCloudBridge.shared.registerFailedPush() }
        }
        if next == .missing {
            Task { await PhonePlaces.shared.lettersAreGone() }
            Task { await iCloudBridge.shared.readMacPairingKey() }
        }
        ChatStore.shared.scheduleQueuedSendDrain()
    }

    func finishLetters() async { await letters?.value }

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
