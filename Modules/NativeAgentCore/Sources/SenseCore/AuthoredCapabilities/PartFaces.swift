import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces.swift` | Face page registration, catalog and snapshot publication, with actor-held sources and demands |

public actor PartFaces {
    public typealias Call = @Sendable (_ id: String, _ input: JSONValue, _ version: String) async -> PartCallResult<PartFace>
    public typealias Run = @Sendable (_ call: PartFace.Call, _ tap: Tap) async throws -> FaceActOutcome
    /// A tap on a row: the page and row, the action's id, the user's door (`mac`, `phone`, `telegram`), and who that door verified: the
    /// paired phone, or Telegram's sender (`device`) in its chat (`chat`). `decided` is true when the stem composed the row that ran (a
    /// lever, a key lever, any row of a page that is not the agent's own), so the tap is the user's decision of that call; a row the agent
    /// drew on its own page is the agent's call, and the tap only asks for it.
    public struct Tap: Sendable, Equatable {
        public let page: String
        public let row: String
        public let action: String
        public let door: String
        public let device: String?
        public let chat: String?
        public let decided: Bool
        public let renderer: UUID?
        public init(page: String, row: String, action: String, door: String, device: String?, chat: String?, decided: Bool, renderer: UUID? = nil) {
            self.page = page; self.row = row; self.action = action; self.door = door; self.device = device; self.chat = chat
            self.decided = decided
            self.renderer = renderer
        }
    }
    private(set) var run: Run?
    struct UndoKey: Hashable {
        let page: String; let row: String; let door: String; let device: String?; let renderer: UUID?
    }
    struct Inverse {
        let operation: UUID
        let call: PartFace.Call
        let tap: Tap
        let part: String
        let version: String?
    }
    var inverses: [UndoKey: Inverse] = [:]

    public func releaseRenderer(_ renderer: UUID) async {
        inverses = inverses.filter { $0.key.renderer != renderer }
        publication.yield(.releaseRenderer(renderer))
        await flush()
    }

    /// Window readers hold delivery, while every door keeps reading the actor's admitted snapshots.
    public func observe(page: String, reader: UUID, renderer: UUID, titleOnly: Bool = false) async {
        publication.yield(.observe(page, snapshots[page], reader, renderer, titleOnly))
        await flush()
    }

    public func release(reader: UUID) async {
        publication.yield(.release(reader))
        await flush()
    }
    public typealias Read = @Sendable () async throws -> (face: PartFace, epoch: UInt64)
    private var natives: [String: Read] = [:]
    /// What the owner of a page the agent draws reads: the facts the page's part is given (its `keys` bind the face's rows), the record position
    /// they were read at, the user's levers the owner composes (the page's `levers`, and `keyLevers`: rows keyed like the face's, whose
    /// actions ride every face row with that id), and whether something is owed. Neither kind of lever is among the facts.
    public struct Packet: Sendable {
        public let facts: JSONValue
        public let epoch: UInt64
        public let levers: [PartFace.Section]
        public let keyLevers: [PartFace.Section]
        public let owed: Bool
        public let readingSources: [String: [String]]
        public init(facts: JSONValue, epoch: UInt64, levers: [PartFace.Section] = [], keyLevers: [PartFace.Section] = [], owed: Bool = false,
                    readingSources: [String: [String]] = [:]) {
            self.facts = facts; self.epoch = epoch; self.levers = levers; self.keyLevers = keyLevers; self.owed = owed
            self.readingSources = readingSources
        }
    }
    public typealias PacketRead = @Sendable () async throws -> Packet
    private(set) var packets: [String: (part: String, read: PacketRead)] = [:]
    private var own: [String: PartFaceCatalog.Claim] { catalog?.claims ?? [:] }
    /// The pages the stem registered (its lever pages and the pages its owners' packets key): their rows' calls are the stem's. A page of the
    /// agent's own is never one, whenever its claim changes.
    private(set) var stemPages: Set<String> = []
    private let ownPagesRead = LatestRead()
    private var ownEpochs: [String: UInt64] = [:]
    /// Only the engine's pages hold the agent's own pages; other projection owners never read them.
    private var holdsOwnPages = false
    public private(set) var snapshots: [String: PartFaceSnapshot] = [:]
    private let dataRoot: URL
    private let call: Call
    struct PageRead {
        let gate = LatestRead()
        var itemRequest: UUID?
        var transient: PartFaceSnapshot?
    }
    var reads: [String: PageRead] = [:]
    /// The input each page's ready face was drawn from: a face is a pure reading of its input, so the same selected version over the same
    /// input reuses it whatever epoch carried it, and different input always draws again.
    private var drawnFrom: [String: JSONValue] = [:]
    struct Source: Sendable {
        let part: String; let epoch: UInt64; let input: JSONValue; let unavailable: String?; let owed: Bool
        var levers: [PartFace.Section]? = nil; var keyLevers: [PartFace.Section]? = nil; var bound = false; var native = false
        var readingSources: [String: [String]] = [:]

        nonisolated func snapshot(_ version: String?, _ status: PartFaceSnapshot.Status, _ face: PartFace?,
                                  _ error: PartCallError?) -> PartFaceSnapshot {
            var snapshot = PartFaceSnapshot(part: part, version: version, sourceEpoch: epoch, status: status, face: face, error: error,
                                            owed: owed, levers: levers, keyLevers: keyLevers)
            snapshot.readingSources = readingSources
            return snapshot
        }
    }
    private(set) var sources: [String: Source] = [:]
    /// A reading drawn from a source epoch older than the page's publication: its caller keeps it as its own coherent reading, and it leaves
    /// the gate without publishing, so publication never moves back and no newer read still in flight is retired by it. It is never content.
    private struct Superseded: Error { let reading: PartFaceSnapshot }
    private var observers: [NotificationCenter.ObservationToken] = []
    private var keyringObservation: Task<Void, Never>?
    private(set) var stopped = false
    private var refreshes: [String: Task<Void, Never>] = [:]

    private enum Publication: Sendable {
        case snapshot(String, PartFaceSnapshot)
        case transient(String, PartFaceSnapshot?)
        case observe(String, PartFaceSnapshot?, UUID, UUID, Bool)
        case release(UUID)
        case releaseRenderer(UUID)
        case catalog(PartFaceCatalog)
        case flush(CheckedContinuation<Bool, Never>)
    }
    private let publication: AsyncStream<Publication>.Continuation
    private let publishing: Task<Void, Never>

    public init(dataRoot: URL, feed: FaceFeedSource? = nil,
                            key: @escaping @Sendable (String) -> FaceKey = { .page($0) }, call: @escaping Call) {
        self.dataRoot = dataRoot; self.call = call
        let (values, publication) = AsyncStream.makeStream(of: Publication.self)
        self.publication = publication
        publishing = Task.detached {
            var readers: [UUID: (renderer: UUID, slots: Set<FaceKey>)] = [:]
            for await value in values {
                switch value {
                case .snapshot(let id, let snapshot):
                    if let feed, key(id) != .page(id) || readers.values.contains(where: { $0.slots.contains(key(id)) }) {
                        await feed.post(snapshot, at: key(id))
                    }
                    if let feed, readers.values.contains(where: { $0.slots.contains(.pageTitle(id)) }) {
                        await feed.post(PageTitleFace(title: snapshot.face?.title), at: .pageTitle(id))
                    }
                    NotificationCenter.default.post(PageFacePublished(page: id), subject: id as NSString)
                case .transient(let id, let snapshot):
                    if let snapshot { await feed?.post(snapshot, at: key(id)) }
                    else { await feed?.remove(key(id)) }
                case .observe(let id, let snapshot, let reader, let renderer, let titleOnly):
                    let slot: FaceKey = titleOnly ? .pageTitle(id) : key(id)
                    readers[reader, default: (renderer: renderer, slots: [])].slots.insert(slot)
                    if let feed, let snapshot {
                        if titleOnly { await feed.post(PageTitleFace(title: snapshot.face?.title), at: slot) }
                        else { await feed.post(snapshot, at: slot) }
                    }
                case .release(let identity), .releaseRenderer(let identity):
                    let released = readers.filter {
                        if case .release = value { return $0.key == identity }
                        return $0.value.renderer == identity
                    }
                    for reader in released.keys { readers.removeValue(forKey: reader) }
                    for slot in Set(released.values.flatMap(\.slots)) where !readers.values.contains(where: { $0.slots.contains(slot) }) {
                        if let feed { await feed.remove(slot) }
                    }
                case .catalog(let catalog):
                    if let feed { await feed.post(catalog, at: PageFaceKey.catalog) }
                    NotificationCenter.default.post(PageCatalogPublished())
                case .flush(let continuation): continuation.resume(returning: true)
                }
            }
        }
    }

    /// Register before the first source read; no actor-isolated resources are installed by the nonisolated initializer.
    private func observe() {
        guard !stopped, observers.isEmpty else { return }
        let changes = StoreChangeBus.shared.changes()
        keyringObservation = Task { [weak self] in
            for await change in changes where change.store == .keyring {
                guard !Task.isCancelled else { return }
                await self?.keyringChanged()
            }
        }
        observers = [NotificationCenter.default.addObserver(of: nil, for: AbilityStore.DidChange.self) { [weak self] event in
            await self?.changed(event.path)
        }, NotificationCenter.default.addObserver(of: nil, for: AbilityStore.NotebookDidChange.self) { [weak self] event in
            await self?.notebookChanged(event.part)
        }]
    }

    private func keyringChanged() async {
        guard !stopped else { return }
        let pages = snapshots.filter { _, snapshot in
            snapshot.drawnFace?.sections.contains { $0.block?.receiver?.hasPrefix("keyring:") == true } == true
        }.map(\.key)
        for page in pages { await reproject(page: page) }
    }

    private func notebookChanged(_ part: String) async {
        guard !stopped else { return }
        for (page, claim) in own where claim == .success(part) { await refresh(page: page) }
    }

    isolated deinit {
        publication.finish()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        keyringObservation?.cancel()
        for task in refreshes.values { task.cancel() }
    }

    private func changed(_ path: String) async {
        guard !stopped else { return }
        let root = AbilityStore(dataRoot: dataRoot).root
        let url = URL(fileURLWithPath: path)
        let changedPart: String?
        if url.path == root.path { changedPart = nil }
        else if url.deletingLastPathComponent().path == root.path { changedPart = url.lastPathComponent }
        else { return }
        if holdsOwnPages { await ownPages() }
        for (id, source) in sources where changedPart == nil || source.part == changedPart {
            guard !source.native else { continue }
            let previous = refreshes[id]
            previous?.cancel()
            gate(id).write { drawnFrom.removeValue(forKey: id) }
            refreshes[id] = Task { [weak self] in
                if let previous { await settle { await previous.value } }
                guard !Task.isCancelled else { return }
                await self?.reproject(page: id)
            }
        }
    }

    func reproject(page id: String) async {
        if packets[id] != nil { await refresh(page: id) }
        else if let current = sources[id] {
            _ = await sourceChanged(id: current.part, page: id, epoch: current.epoch, input: current.input,
                unavailable: current.unavailable, owed: current.owed, levers: current.levers, keyLevers: current.keyLevers,
                bound: current.bound)
        }
    }

    func gate(_ id: String) -> LatestRead {
        if let read = reads[id] { return read.gate }
        let read = PageRead(); reads[id] = read; return read.gate
    }

    /// Frozen packet changes advance the source epoch; missing packets stay explicit. Each read returns its result; LatestRead alone publishes.
    /// Cancelled reads preserve the last snapshot and never enter the version/epoch cache. `id` is the part that draws it; `page` the key it
    /// is published under (the part's id when omitted). A `bound` face keeps only rows its input's keys allow, and the user's levers
    /// (`levers`, `keyLevers`) stand beside it whatever it draws or fails to draw.
    @discardableResult
    public func sourceChanged(id part: String, page: String? = nil, epoch: UInt64, input: JSONValue, unavailable: String? = nil,
        owed: Bool = false, levers: [PartFace.Section]? = nil, keyLevers: [PartFace.Section]? = nil, bound: Bool = false) async -> PartFaceSnapshot {
        observe()
        let id = page ?? part
        let source = Source(part: part, epoch: epoch, input: input, unavailable: unavailable, owed: owed, levers: levers, keyLevers: keyLevers,
                            bound: bound)
        do {
            return try await gate(id).read({ try await projectSource(source, page: id) }, publish: {
                self.publish($0, page: id, source: source)
            })
        } catch let superseded as Superseded {
            return superseded.reading
        } catch {
            return source.snapshot(nil, .failed, nil,
                                   (error as? PartCallError) ?? .init(code: "cancelled", message: "The projection owner was stopped."))
        }
    }

    /// The caller's admission spans the source read and this projection; only its accepted publication may replace the retained source.
    private func projectSource(_ source: Source, page id: String) async throws -> PartFaceSnapshot {
        if Task.isCancelled || stopped { throw PartCallError(code: "cancelled", message: "The projection owner was stopped.") }
        let root = dataRoot, run = call, cached = snapshots[id], previousInput = drawnFrom[id]
        let work = Task.detached(priority: .userInitiated) {
            let version: String
            do {
                guard let file = try AbilityStore(dataRoot: root).read(id: source.part),
                      file.record["status"] == .string("active"),
                      file.part["face"]?.objectValue?["projection"] == .bool(true),
                      let selected = file.record["codeFingerprint"]?.stringValue else {
                    throw PartCallError(code: "unavailable", message: "The part has no selected projection face.")
                }
                version = selected
            } catch {
                return source.snapshot(nil, .unavailable, nil, .init(code: "unavailable", message: error.localizedDescription))
            }
            if let unavailable = source.unavailable {
                return source.snapshot(version, .unavailable, nil, .init(code: "unavailable", message: unavailable))
            }
            if let cached, cached.version == version, cached.status == .ready, previousInput == source.input {
                do { return source.snapshot(version, .ready, try cached.face?.readingSecretStatus(page: id), cached.error) }
                catch {
                    return source.snapshot(version, .failed, nil, .init(code: "keyring_unavailable", message: error.localizedDescription))
                }
            }
            switch await run(source.part, source.input, version) {
            case .success(let face):
                do {
                    let drawn = source.bound ? try face.bound(to: PartFace.Keys(packet: source.input), levers: source.levers ?? [],
                                                              keyLevers: source.keyLevers ?? []) : face
                    return source.snapshot(version, .ready, try drawn.readingSecretStatus(page: id), nil)
                } catch {
                    return source.snapshot(version, .failed, nil,
                                           (error as? PartCallError) ?? .init(code: "bad_face", message: error.localizedDescription))
                }
            case .failure(let error):
                return source.snapshot(version, .failed, nil, error)
            }
        }
        let snapshot = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        if let error = snapshot.error, error.code == "cancelled" { throw error }
        if let current = sources[id], source.epoch < current.epoch { throw Superseded(reading: snapshot) }
        return snapshot
    }

    /// An unchanged page keeps its snapshot, so every door (the phone's included) sees unchanged bytes and nothing moves. A part's ready face
    /// records the input it was drawn from.
    private func publish(_ snapshot: PartFaceSnapshot, page id: String, source: Source? = nil) {
        guard !stopped, !Task.isCancelled else { return }
        if let source { sources[id] = source }
        if snapshot.status == .ready, let source, !source.native { drawnFrom[id] = source.input } else { drawnFrom.removeValue(forKey: id) }
        let last = snapshots[id]
        guard last?.part != snapshot.part || last?.version != snapshot.version || last?.face != snapshot.face || last?.status != snapshot.status
            || last?.owed != snapshot.owed || last?.levers != snapshot.levers
            || last?.keyLevers != snapshot.keyLevers || last?.error != snapshot.error
            || last?.readingSources != snapshot.readingSources else { return }
        var snapshot = snapshot
        snapshot.pageRevision = UUID().uuidString
        snapshots[id] = snapshot
        publication.yield(.snapshot(id, snapshot))
    }

    public func register(page id: String, read: @escaping Read) {
        natives[id] = read
        stemPages.insert(id)
    }

    public func register(page id: String, part: String, read: @escaping PacketRead) {
        packets[id] = (part, read)
        stemPages.insert(id)
    }

    /// A source owner pushes its finished packets; opening this page only reads the last posted snapshot.
    public func register(page id: String) {
        stemPages.insert(id)
    }

    public func publishTransient(page id: String, subject: String, face: PartFace, levers: [PartFace.Section]) {
        guard !stopped, !Task.isCancelled else { return }
        gate(id).write {
            let snapshot = PartFaceSnapshot(part: subject, version: nil, sourceEpoch: 0,
                status: .ready, face: face, error: nil, owed: false, levers: levers, pageRevision: UUID().uuidString)
            reads[id]?.transient = snapshot
            publication.yield(.transient(id, snapshot))
        }
    }

    public func retireTransient(page id: String) async {
        guard let read = reads.removeValue(forKey: id) else { return }
        read.gate.write { publication.yield(.transient(id, nil)) }
        await flush()
    }

    public enum Drawer: Sendable, Equatable { case part(String), stem }

    public func drawer(page id: String) -> Drawer? {
        if natives[id] != nil { return .stem }
        if let part = packets[id]?.part { return .part(part) }
        if let source = sources[id], !source.native { return .part(source.part) }
        return nil
    }

    @discardableResult
    public func refresh(page id: String) async -> PartFaceSnapshot? {
        if let demand = itemDemands[id] {
            let owner = currentSnapshot(demand.page) ?? demand.snapshot
            do {
                return try await readPresentation(page: demand.page, item: demand.item, request: demand.request,
                                                  stampRevision: demand.parentRevision != nil)
            } catch is CancellationError {
                return .init(part: owner.part, version: owner.version, sourceEpoch: owner.sourceEpoch, status: .failed, face: nil,
                             error: .init(code: "cancelled", message: "The page read was cancelled."), owed: owner.owed)
            } catch {
                return .init(part: owner.part, version: owner.version, sourceEpoch: owner.sourceEpoch,
                    status: .failed, face: nil, error: (error as? PartCallError) ?? .init(code: "read_failed", message: error.localizedDescription),
                    owed: owner.owed)
            }
        }
        observe()
        let failure: PartCallError?
        if let inventoryFailure = ownPageFailure, own[id] != nil || !stemPages.contains(id) { failure = inventoryFailure }
        else if case .failure(let claimFailure)? = own[id] { failure = claimFailure }
        else { failure = nil }
        if let failure {
            let snapshot = PartFaceSnapshot(part: id, version: nil, sourceEpoch: ownEpochs[id] ?? 0,
                status: .failed, face: nil, error: failure, owed: true)
            gate(id).write { publish(snapshot, page: id) }
            return snapshot
        }
        if let read = natives[id] {
            return await readNative(page: id, at: sources[id]?.epoch ?? 0, owed: sources[id]?.owed ?? false, read: read)
        }
        guard let reader = packets[id] else { return snapshots[id] }
        let floor = sources[id]?.epoch ?? 0, owed = sources[id]?.owed ?? false
        do {
            let result = try await gate(id).read({ () async throws -> (PartFaceSnapshot, Source?) in
                let packet: Packet
                do { packet = try await Self.readOffMain(reader.read) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    // A packet that could not be read publishes its cause in its original admission, never an empty page.
                    let failed = PartFaceSnapshot(part: reader.part, version: nil, sourceEpoch: floor, status: .failed, face: nil,
                        error: (error as? PartCallError) ?? .init(code: "read_failed", message: error.localizedDescription), owed: owed)
                    return (failed, nil)
                }
                let source = Source(part: reader.part, epoch: packet.epoch, input: packet.facts, unavailable: nil, owed: packet.owed,
                    levers: packet.levers.isEmpty ? nil : packet.levers, keyLevers: packet.keyLevers.isEmpty ? nil : packet.keyLevers,
                    bound: true, readingSources: packet.readingSources)
                return (try await projectSource(source, page: id), source)
            }, publish: { snapshot, source in
                self.publish(snapshot, page: id, source: source)
            })
            return result.0
        } catch let superseded as Superseded {
            return superseded.reading
        } catch is CancellationError {
            return .init(part: reader.part, version: nil, sourceEpoch: floor, status: .failed, face: nil,
                         error: .init(code: "cancelled", message: "The page read was cancelled."), owed: owed)
        }
        catch {
            return .init(part: reader.part, version: nil, sourceEpoch: floor, status: .failed, face: nil,
                         error: (error as? PartCallError) ?? .init(code: "read_failed", message: error.localizedDescription), owed: owed)
        }
    }

    public private(set) var catalog: PartFaceCatalog?
    private var ownPageFailure: PartCallError? { catalog?.failure }

    @discardableResult public func ownPages() async -> Result<Void, PartCallError> {
        observe()
        holdsOwnPages = true
        let root = dataRoot
        let result: Result<[String: PartFaceCatalog.Claim], PartCallError> = await ownPagesRead.read({
            do {
                let parts = try await Task.detached(priority: .utility) { try AbilityStore(dataRoot: root).pageParts() }.value
                try Task.checkCancellation()
                return .success(self.pageClaims(parts))
            } catch {
                return .failure((error as? PartCallError) ?? .init(
                    code: error is CancellationError ? "cancelled" : "page_inventory_failed", message: error.localizedDescription))
            }
        }, publish: { result in
            switch result {
            case .success(let claims):
                self.publishOwnPages(claims)
            case .failure(let failure):
                self.publishCatalog(.init(claims: self.own, failure: failure))
                for page in self.own.keys {
                    self.gate(page).write {
                        self.publish(.init(part: page, version: nil, sourceEpoch: self.ownEpochs[page] ?? 0,
                            status: .failed, face: nil, error: failure, owed: true), page: page)
                    }
                }
            }
        })
        return result.map { _ in () }
    }

    private func pageClaims(_ parts: [(part: String, page: String)]) -> [String: PartFaceCatalog.Claim] {
        var claimed: [String: PartFaceCatalog.Claim] = [:]
        for (page, group) in Dictionary(grouping: parts, by: \.page) {
            let names = group.map(\.part).sorted().joined(separator: ", ")
            if stemPages.contains(page) {
                claimed[page] = .failure(.init(code: "page_claim_conflict", message: "\(names) claims the stem's page \(page)."))
            } else if group.count > 1 {
                claimed[page] = .failure(.init(code: "page_claim_conflict", message: "\(names) all claim page \(page)."))
            } else if let claim = group.first { claimed[page] = .success(claim.part) }
        }
        return claimed
    }

    private func publishCatalog(_ value: PartFaceCatalog) {
        guard !stopped, !Task.isCancelled, catalog != value else { return }
        catalog = value
        publication.yield(.catalog(value))
    }

    private func publishOwnPages(_ claimed: [String: PartFaceCatalog.Claim]) {
        guard !stopped, !Task.isCancelled else { return }
        let recovering = catalog?.failure != nil
        let changed = Set(own.keys).union(claimed.keys).filter { own[$0] != claimed[$0] || recovering }
        publishCatalog(.init(claims: claimed))
        for page in changed {
            inverses = inverses.filter { $0.key.page != page }
            refreshes.removeValue(forKey: page)?.cancel()
            gate(page).write {
                drawnFrom.removeValue(forKey: page)
                sources.removeValue(forKey: page)
                snapshots.removeValue(forKey: page)
            }
            if !stemPages.contains(page) { packets.removeValue(forKey: page); ownEpochs.removeValue(forKey: page) }
            if case .success(let part)? = claimed[page] {
                let root = dataRoot
                packets[page] = (part, { [weak self] in
                    guard let self else { throw PartCallError(code: "cancelled", message: "The projection owner was stopped.") }
                    let epoch = try await self.nextOwnEpoch(page)
                    return try await Self.notebookPacket(dataRoot: root, part: part, epoch: epoch)
                })
            }
            if claimed[page] == nil, !stemPages.contains(page) { publishRemoval(page) }
            Task { [weak self] in await self?.refresh(page: page) }
        }
    }

    public nonisolated static func ownPageRefusal(_ page: String) -> String? { AppDoorNames.ownPageRefusal(page) }

    private func nextOwnEpoch(_ page: String) throws -> UInt64 {
        let (epoch, overflow) = (ownEpochs[page] ?? 0).addingReportingOverflow(1)
        guard !overflow else { throw PartCallError(code: "page_epoch_exhausted", message: "Page \(page) exhausted its source epochs.") }
        ownEpochs[page] = epoch
        return epoch
    }

    @concurrent nonisolated private static func notebookPacket(dataRoot: URL, part: String, epoch: UInt64) async throws -> Packet {
        do {
            let facts = try AbilityStore.notebook(dataRoot: dataRoot, id: part, call: .page)
            return Packet(facts: facts, epoch: epoch)
        } catch let failure as SenseFailure {
            throw PartCallError(code: failure.code, message: failure.message)
        }
    }

    /// Every registered reader (native, packet and notebook) enters on the concurrent executor; readers copy observable values in short main hops.
    /// Cancellation remains in the caller's task.
    @concurrent nonisolated static func readOffMain<Value: Sendable>(_ read: @Sendable () async throws -> Value) async throws -> Value {
        try await read()
    }

    @concurrent nonisolated private static func project(page id: String, at floor: UInt64, owed: Bool, read: Read) async throws -> PartFaceSnapshot {
        do {
            let (face, epoch) = try await readOffMain(read)
            return .init(part: id, version: "native", sourceEpoch: epoch, status: .ready, face: face, error: nil, owed: owed)
        } catch is CancellationError { throw CancellationError() }
        catch {
            return .init(part: id, version: "native", sourceEpoch: floor, status: .failed, face: nil,
                error: (error as? PartCallError) ?? .init(code: "read_failed", message: error.localizedDescription), owed: owed)
        }
    }

    private func readNative(page id: String, at floor: UInt64, owed: Bool, read: @escaping Read) async -> PartFaceSnapshot {
        observe()
        do {
            return try await gate(id).read({
                let snapshot = try await Self.project(page: id, at: floor, owed: owed, read: read)
                try Task.checkCancellation()
                if snapshot.status == .ready, let source = sources[id], snapshot.sourceEpoch < source.epoch {
                    throw Superseded(reading: snapshot)
                }
                return snapshot
            }, publish: {
                let source: Source? = $0.status == .ready
                    ? Source(part: id, epoch: $0.sourceEpoch, input: .null, unavailable: nil, owed: owed, native: true) : nil
                self.publish($0, page: id, source: source)
            })
        } catch let superseded as Superseded {
            return superseded.reading
        } catch {
            return .init(part: id, version: nil, sourceEpoch: floor, status: .failed, face: nil,
                error: .init(code: "cancelled", message: "The projection owner was stopped."), owed: owed)
        }
    }

    public func runs(_ run: @escaping Run) { self.run = run }

    public typealias DemandRead = @Sendable (PartFace.Call) async throws -> JSONValue
    var demandRead: DemandRead?
    var documentProjection: Call?

    /// A document behind a row (a tool's schema, an ability's code, a guidance text) is never in the face: the row opens
    /// `page:<page>/<item>`, and every door reads the document on demand from the page's owner.
    public typealias Body = @MainActor @Sendable (_ item: String) async throws -> String
    var bodies: [String: Body] = [:]
    var bodyClaims: [String: @Sendable (String) async throws -> Bool] = [:]


    public typealias Item = @Sendable (_ item: String, _ request: FaceReadRequest) async throws -> PartFace
    package typealias SourcedItem = @Sendable (_ item: String, _ request: FaceReadRequest) async throws
        -> (face: PartFace, sources: [String: [String]])
    var items: [String: SourcedItem] = [:]
    var itemClaims: [String: @Sendable (String) async throws -> Bool] = [:]
    struct ItemDemand: Sendable {
        let page: String
        let item: String
        let request: FaceReadRequest
        let parentRevision: String?
        let snapshot: PartFaceSnapshot
    }
    /// Request-scoped answers belong to held demands, outside the top-level pages exported to the phone.
    /// The scope includes the request id: a second door reading the same page/item cannot replace the first answer.
    var itemDemands: [String: ItemDemand] = [:]



    public func remove(id: String) async {
        inverses = inverses.filter { $0.key.page != id }
        let task = refreshes.removeValue(forKey: id)
        task?.cancel()
        sources.removeValue(forKey: id)
        items.removeValue(forKey: id)
        itemClaims.removeValue(forKey: id)
        itemDemands = itemDemands.filter { $0.value.page != id }
        drawnFrom.removeValue(forKey: id)
        gate(id).write { snapshots.removeValue(forKey: id) }
        publishRemoval(id)
        if let task { await settle { await task.value } }
    }

    /// Retire publication and cancel synchronously before native quit waits; the owner must await the returned settlement drain.
    public func stop() -> Task<Void, Never> {
        inverses.removeAll()
        itemDemands.removeAll()
        items.removeAll()
        itemClaims.removeAll()
        stopped = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        let tasks = Array(refreshes.values)
            + (keyringObservation.map { [$0] } ?? [])
        keyringObservation = nil
        for task in tasks { task.cancel() }
        refreshes.removeAll()
        for id in sources.keys { gate(id).write { snapshots.removeValue(forKey: id) } }
        sources.removeAll()
        drawnFrom.removeAll()
        publication.finish()
        let publishing = publishing
        return Task.detached {
            await settle { for task in tasks { await task.value } }
            await publishing.value
        }
    }

    /// An explicit owner removal clears the drawn value; an unfinished read never means removal.
    private func publishRemoval(_ id: String) {
        inverses = inverses.filter { $0.key.page != id }
        guard !stopped else { return }
        publication.yield(.snapshot(id, .init(part: id, version: nil, sourceEpoch: 0, status: .unavailable, face: nil,
            error: .init(code: "page_removed", message: "The owner removed the \(id) face."), owed: false)))
    }

    public func close() async {
        await stop().value
    }

    /// Finish handing admitted values to the feed before a capture asks it to draw.
    public func flush() async {
        let admitted = await withCheckedContinuation { continuation in
            if case .terminated = publication.yield(.flush(continuation)) { continuation.resume(returning: false) }
        }
        if !admitted { await publishing.value }
    }
}
