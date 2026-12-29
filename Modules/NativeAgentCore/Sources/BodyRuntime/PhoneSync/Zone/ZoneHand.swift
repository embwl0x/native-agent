import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand.swift` | The Mac's hand on the conversation's zone: one road per pairing, replaced whole when its zone is gone, with a reader, and a layer of words, one of the names of the newest rows, one of files, one of what stands now and one of the pages, which lay nothing until there is a phone, woken by the bell, turns, saved rows and a page that moved, and resting exactly as long as iCloud asks |

actor ZoneHand {
    final class Road: Sendable {
        let transport: CloudKitDeviceTransport
        let secret: Data
        let zone: String
        let store: ZoneStore

        init(_ transport: CloudKitDeviceTransport, _ secret: Data, _ zone: String, _ store: ZoneStore) {
            self.transport = transport
            self.secret = secret
            self.zone = zone
            self.store = store
        }
    }

    struct LiveAnswer: Sendable {
        let session: String
        let id: String
        let run: String
        let source: String
        var text = ""
        var shown: [PersistedAttachment] = []
        var files: [ZoneMessage.File]?
        var uploads: [Int: Upload] = [:]
        var isReady = true
        var presence = PhoneTurnPresence()
        var place: Double?
        var times = ZoneMessage.Times()
        var isOwed = true
        var hasEnded = false
        var kept: SpokenBoundary?
        var urgent = false
        var sentProse = false
        var preparing = false

        var name: String { ZoneName.message(id, in: session) }

        mutating func append(_ delta: String) -> Bool {
            let first = times.firstWord == nil && delta.contains { !$0.isWhitespace }
            if first { times.firstWord = Date(); urgent = true }
            text += delta
            _ = presence.receive(.delta(delta))
            isOwed = true
            return first
        }
    }

    private enum Layer: String, CaseIterable {
        case newest, files, now, pages, outcomes

        var operation: String {
            switch self {
            case .newest: ZoneHand.newestOperation
            case .files: "conversation files"
            case .now: ZoneHand.nowOperation
            case .pages: ZoneHand.pagesOperation
            case .outcomes: "phone outcomes"
            }
        }
    }

    static let pagesOperation = "pages"

    unowned let sync: DeviceSync
    var road: Road?
    var isRunning = false
    var isWatched = false
    var watchTried: ContinuousClock.Instant?
    var isHeldKnown = false
    var dirty: Set<String> = []
    var isIndexDirty = true
    var laying: String?
    var titles: [String: String]?
    var live: [String: LiveAnswer] = [:]
    var arrivals: [Arrival] = []
    var messagesChanged = true
    var ended: Set<String> = []
    var speaking: [String: (session: String, opening: UUID)] = [:]
    var growingSave: Task<Void, Never>?
    var growingBatch: (names: Set<String>, save: Task<Void, any Error>)?
    var growingRest: Task<Void, Never>?
    var waiting: [String: [CheckedContinuation<Void, any Error>]] = [:]
    var order: [String] = []
    var pagesAt: Date?
    var pagesAsked: [String: Date] = [:]
    var pagesAnswered: [String: Date] = [:]
    var pagesOwed = PagesOwed()
    private var tap: Task<Void, Never>?
    private var changes: [NotificationCenter.ObservationToken] = []
    var letters: Task<Void, Never>?
    var lettersChanged = true
    var cleanupDue = true
    var sendingRequests: Set<String> = []
    var importedRequests = false
    var requestsChanged = true
    private var generation = 0
    private var naps: [String: Task<Void, Never>] = [:]
    private var parked: [String: CheckedContinuation<Void, Never>] = [:]
    var woken: Set<String> = []

    init(sync: DeviceSync) { self.sync = sync }

    func start() -> Int {
        stop(generation)
        isRunning = true
        generation += 1
        let mine = generation
        isIndexDirty = true
        let (events, tapped) = AsyncStream<ChatLiveTap.Event>.makeStream()
        sync.liveTurns.listen(tapped)
        tap = Task { [weak self] in for await event in events { await self?.grow(event) } }
        watchTheMac()
        Task { await read(generation: mine) }
        Task(priority: .utility) { await lay(generation: mine) }
        for layer in Layer.allCases { Task { await keep(layer, generation: mine) } }
        return mine
    }

    private func watchTheMac() {
        let center = NotificationCenter.default
        changes = [
            center.addObserver(for: AgentMessageStanding.Moved.self) { [weak self] in await self?.changed(session: $0.session) },
            center.addObserver(for: ChatTranscriptDidChange.self) { [weak self] in await self?.changed(session: $0.sessionID) },
            center.addObserver(for: ChatSessionIndexFile.DidChange.self) { [weak self] _ in await self?.indexChanged() },
            center.addObserver(for: ViewSettled.self) { [weak self] in await self?.changed(session: $0.session) },
            center.addObserver(for: InlineInteractionDelivery.Changed.self) { [weak self] _ in await self?.cardsMayDiffer() },
            center.addObserver(for: PageFacePublished.self) { [weak self] _ in await self?.pageMoved() },
            center.addObserver(for: DeskFacade.PageRead.self) { [weak self] _ in await self?.titlesMayDiffer() },
            center.addObserver(for: WaitingList.DidChange.self) { [weak self] _ in await self?.wake("now") },
            center.addObserver(for: ForPerson.DidChange.self) { [weak self] _ in await self?.wake("now") },
            center.addObserver(for: ChatCancelFlag.InFlightDidChange.self) { [weak self] _ in await self?.admissionChanged() }
        ]
    }

    func stop(_ run: Int) {
        guard run == generation else { return }
        sync.liveTurns.listen(nil)
        tap?.cancel()
        for change in changes { NotificationCenter.default.removeObserver(change) }
        changes = []
        isRunning = false
        generation += 1
        road = nil
        live.removeAll()
        failWaiting(CancellationError())
        letters?.cancel()
        for nap in naps.values { nap.cancel() }
        for wait in parked.values { wait.resume() }
        parked.removeAll()
        naps.removeAll()
        woken.removeAll()
        arrivals.removeAll()
    }

    func isCurrent(_ mine: Int) -> Bool { isRunning && mine == generation }

    func wake() {
        requestsChanged = true
        for loop in ["read", "lay"] + Layer.allCases.map(\.rawValue) { wake(loop) }
    }

    func wake(_ loop: String) {
        if let wait = parked.removeValue(forKey: loop) { wait.resume() }
        else if let nap = naps[loop] { nap.cancel() }
        else { woken.insert(loop) }
    }

    func rest(_ loop: String, for seconds: TimeInterval? = nil, after failure: (any Error)? = nil) async {
        let mine = generation
        if let asked = failure.flatMap(DeviceSyncError.retryAfter) {
            do { try await Task.sleep(for: .seconds(asked)) } catch {}
            if isCurrent(mine) { woken.remove(loop) }
            return
        }
        guard woken.remove(loop) == nil else { return }
        guard let seconds else {
            await withCheckedContinuation { parked[loop] = $0 }
            return
        }
        let nap = Task { do { try await Task.sleep(for: .seconds(seconds)) } catch {} }
        naps[loop] = nap
        await nap.value
        guard isCurrent(mine) else { return }
        naps[loop] = nil
        woken.remove(loop)
    }

    func retentionDue() {
        cleanupDue = true
        wake("lay")
    }

    func phoneLooks() {
        for run in live.keys { live[run]?.isOwed = true }
        showGrowing()
        wake("read")
        wake("pages")
    }

    private func read(generation mine: Int) async {
        while isCurrent(mine) {
            var failure: (any Error)?
            do {
                try await sync.bridge.prepareRead()
                if let road = try await currentRoad(), isCurrent(mine) {
                    if !isHeldKnown, try road.store.isWhole { try await takeWhatWaits(road) }
                    let found = try await readWhatChanged(road)
                    guard self.road === road else { continue }
                    if messagesChanged { try await takeWhatWaits(road) }
                    await sync.bridge.noteRead(found)
                }
            } catch {
                failure = error
                await sync.bridge.noteRead(error)
            }
            guard isCurrent(mine) else { return }
            await rest("read", for: sync.phonesLooking.isAny ? 1 : NAMacPresence.receiveInterval, after: failure)
        }
    }

    private func lay(generation mine: Int) async {
        while isCurrent(mine) {
            var isOwed = false, failure: (any Error)?
            do {
                if let road = try await currentRoad(), try await isAwaited(road) {
                    isOwed = try await layWhatIsOwed(road, generation: mine)
                }
                else { failWaiting(DeviceSyncError.notConfigured) }
            } catch {
                isOwed = true
                failure = error
                failWaiting(error)
                await note("conversation", error)
            }
            guard isCurrent(mine) else { return }
            await rest("lay", for: isOwed ? NAMacPresence.receiveInterval : nil, after: failure)
        }
    }

    private func keep(_ layer: Layer, generation mine: Int) async {
        while isCurrent(mine) {
            var isOwed = false, failure: (any Error)?
            do {
                if let road = try await currentRoad(), try await isAwaited(road) { isOwed = try await lay(layer, road) }
            } catch {
                isOwed = true
                failure = error
                await note(layer.operation, error)
            }
            guard isCurrent(mine) else { return }
            await rest(layer.rawValue, for: isOwed ? NAMacPresence.receiveInterval : nil, after: failure)
        }
    }

    private func lay(_ layer: Layer, _ road: Road) async throws -> Bool {
        switch layer {
        case .newest: try await layNewest(road)
        case .files: return try await layFilesOwed(road)
        case .now: try await layNow(road)
        case .pages: try await layPages(road)
        case .outcomes: return try await sync.bridge.publishOwedOutcomes()
        }
        return false
    }

    func note(_ operation: String, _ error: any Error) async {
        guard !(error is CancellationError) else { return }
        await sync.bridge.recordSendResult(operation: operation, error: error)
        nativeLog("[iCloudBridge] %@ failed: %@", operation, error.localizedDescription)
    }

    func currentRoad() async throws -> Road? {
        guard isRunning, let transport = await sync.bridge.zoneTransport else { return nil }
        let secret = try await currentSecret()
        let zone = ZoneName.zone(pairing: secret)
        guard isRunning else { return nil }
        if let road, road.zone == zone, road.transport === transport { return road }
        let opened = Road(transport, secret, zone, try ZoneStore(storeURL(zone)))
        enter(opened)
        await removeEarlierZones(transport)
        cardsMayDiffer()
        await titlesMayDiffer()
        return opened
    }

    private func currentSecret() async throws -> Data {
        try await sync.storage.perform { try PairingSecret.requireExistingSecret() }
    }

    private func isEarlier(_ zone: String) async throws -> Bool {
        let current = ZoneName.zone(pairing: try await currentSecret())
        return zone != current
    }

    func storeURL(_ zone: String) -> URL {
        ICloudSyncStatePaths.stateDirectory(dataRoot: sync.dataRoot).appendingPathComponent(zone + ".sqlite")
    }

    private func enter(_ opened: Road) {
        for arrival in arrivals { wake(arrival.key) }
        arrivals.removeAll()
        messagesChanged = true
        let changedPairing = road?.zone != opened.zone
        road = opened
        cleanupDue = true
        lettersChanged = true
        requestsChanged = true
        isWatched = false
        watchTried = nil
        isHeldKnown = false
        isIndexDirty = true
        titles = nil
        for run in live.keys {
            if changedPairing { live[run]?.sentProse = false }
            live[run]?.place = nil
            live[run]?.isOwed = true
        }
    }

    private func removeEarlierZones(_ transport: CloudKitDeviceTransport) async {
        let folder = ICloudSyncStatePaths.stateDirectory(dataRoot: sync.dataRoot)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "sqlite" {
            let zone = file.deletingPathExtension().lastPathComponent
            guard zone.hasPrefix(ZoneName.zonePrefix) else { continue }
            do {
                guard try await isEarlier(zone) else { continue }
                try await transport.removeZone(zone)
                guard try await isEarlier(zone) else { continue }
                for suffix in ["-wal", "-shm", ""] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            } catch { await note("earlier conversation", error) }
        }
    }

    func layAgain(_ gone: Road) async throws {
        guard road === gone else { return }
        try gone.store.layAgain()
        enter(Road(gone.transport, gone.secret, gone.zone, gone.store))
        try await gone.transport.layZone(gone.zone)
        wake()
    }

    func changed(session: String) {
        dirty.insert(session)
        indexChanged()
    }

    private func indexChanged() {
        isIndexDirty = true
        wake("lay")
    }

    func isAwaited(_ road: Road) async throws -> Bool {
        let devices = try road.store.deviceNames()
        guard let phones = await sync.pairedPhones.checkedPhones() else { return !devices.isEmpty }
        let removed = phones.filter { $0.status == .removed }.map { ZoneName.device($0.id) }
        return phones.contains { $0.status != .removed } || !devices.subtracting(removed).isEmpty
    }

}
