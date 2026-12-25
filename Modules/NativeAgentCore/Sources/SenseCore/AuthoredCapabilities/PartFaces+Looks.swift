import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Looks.swift` | When a page is read: registering arms its sources and reads nothing; a source that moved (`changed`) marks the page or the part it feeds; the first one who looks owns one read and the others join it, a move during a read is kept for the next, and only a page somebody shows (a window's reader, or an owner that says so when asked, `shows`: the phone, a face placing it, a conversation's cards) is read as it moves. A reader that opens it looks (`look`), one that acts on what is held takes the reading that stands (`standing`), one that reads once asks for a reading begun after it asked (`refresh`); a failed reading, or a page that shows live state no source tells of (`signalled: false`), is read again at each look |

extension PartFaces {
    struct Unit: Hashable, Sendable {
        let page: String
        var part: String?
    }

    struct Look {
        struct Reading {
            let task: Task<PartFaceSnapshot?, Never>
            let done: ScopedWaiter
        }
        var moved = true
        var owed = false
        var reading: Reading?
    }

    @discardableResult
    public func look(page id: String, part: String? = nil) async -> PartFaceSnapshot? {
        if itemDemands[id] != nil { return await readDemand(id) }
        return await take(page: id, part: part, owed: true)
    }

    public func standing(page id: String) async -> PartFaceSnapshot? {
        if held(id), let snapshot = snapshots[id] { return snapshot }
        return await take(page: id, part: nil, owed: false)
    }

    @discardableResult
    public func refresh(page id: String, part: String? = nil) async -> PartFaceSnapshot? {
        if itemDemands[id] == nil { mark(units(id, part: part)) }
        return await look(page: id, part: part)
    }

    public func changed(page id: String, part: String? = nil) {
        guard !stopped else { return }
        let units = units(id, part: part)
        mark(units)
        for unit in units { if let part = unit.part { parted[id]?.changes[part] = UUID().uuidString } }
        Task { [weak self] in
            guard let self, await shown(id) else { return }
            _ = await take(page: id, part: part, owed: false)
        }
    }

    public func shows(by looker: UUID, _ showing: (@Sendable (String) async -> Bool)?) { lookers[looker] = showing }

    private func shown(_ id: String) async -> Bool {
        if held(id) { return true }
        for showing in lookers.values { if await showing(id) { return true } }
        return false
    }

    public func armed(page id: String, part: String? = nil) {
        guard units(id, part: part).contains(where: { looks[$0] != nil }) else { return }
        changed(page: id, part: part)
    }

    public func standing(drawnBy part: String) async -> [PartFaceSnapshot] {
        var drawn: [PartFaceSnapshot] = []
        for page in packets.filter({ $0.value.part == part }).keys.sorted() {
            if let snapshot = await standing(page: page) { drawn.append(snapshot) }
        }
        return drawn
    }

    public func standingPages(except passed: Set<String> = []) async -> [String: PartFaceSnapshot] {
        await withTaskGroup(of: Void.self) { group in
            for page in stemPages.union(packets.keys).union((catalog?.claims ?? [:]).keys).subtracting(passed) { group.addTask { _ = await self.standing(page: page) } }
        }
        return snapshots.filter { !passed.contains($0.key) }
    }

    private func units(_ id: String, part: String?) -> [Unit] {
        guard let parts = parted[id]?.parts else { return [Unit(page: id)] }
        return parts.filter { part == nil || $0.id == part }.map { Unit(page: id, part: $0.id) }
    }

    private func mark(_ units: [Unit]) {
        for unit in units { looks[unit]?.moved = true }
    }

    private func take(page id: String, part: String?, owed: Bool) async -> PartFaceSnapshot? {
        guard !stopped else { return snapshots[id] }
        observe()
        if let refused = refusal(page: id) { return refused }
        guard parted[id] != nil else { return hasReader(id) ? await reading(Unit(page: id), owed: owed) : snapshots[id] }
        if snapshots[id] == nil { show(id) }
        await withTaskGroup(of: Void.self) { group in
            for unit in units(id, part: part) { group.addTask { _ = await self.reading(unit, owed: owed) } }
        }
        return Task.isCancelled ? cancelled(page: id) : snapshots[id]
    }

    private func reading(_ unit: Unit, owed: Bool) async -> PartFaceSnapshot? {
        while !Task.isCancelled, !stopped {
            guard let reading = looks[unit]?.reading else {
                guard looks[unit]?.moved != false || owed && looks[unit]?.owed == true else { return snapshots[unit.page] }
                let done = ScopedWaiter()
                looks[unit] = Look(moved: false, reading: .init(task: Task(priority: .userInitiated) { [weak self] in
                    defer { done.resume() }
                    return await self?.read(unit)
                }, done: done))
                continue
            }
            let joins = looks[unit]?.moved == false
            await reading.done.park()
            if joins, !Task.isCancelled { return await reading.task.value }
        }
        return cancelled(page: unit.page)
    }

    private func read(_ unit: Unit) async -> PartFaceSnapshot? {
        let snapshot: PartFaceSnapshot?, ready: Bool
        if let part = unit.part {
            ready = await read(part: part, page: unit.page)
            snapshot = snapshots[unit.page]
        } else {
            snapshot = await read(page: unit.page)
            ready = snapshot?.status == .ready
        }
        looks[unit]?.owed = !ready || unsignalled.contains(unit)
        looks[unit]?.reading = nil
        return snapshot
    }

    func cancelled(page id: String) -> PartFaceSnapshot {
        .init(part: packets[id]?.part ?? id, version: nil, sourceEpoch: sources[id]?.epoch ?? 0, status: .failed, face: nil,
              error: .init(code: "cancelled", message: "The page read was cancelled."), owed: sources[id]?.owed ?? false)
    }

    private func readDemand(_ id: String) async -> PartFaceSnapshot? {
        guard let demand = itemDemands[id] else { return nil }
        let owner = currentSnapshot(demand.page) ?? demand.snapshot
        let failure: PartCallError
        do { return try await readPresentation(page: demand.page, item: demand.item, request: demand.request, refreshing: true) }
        catch is CancellationError { failure = .init(code: "cancelled", message: "The page read was cancelled.") }
        catch { failure = (error as? PartCallError) ?? .init(code: "read_failed", message: error.localizedDescription) }
        return .init(part: owner.part, version: owner.version, sourceEpoch: owner.sourceEpoch, status: .failed, face: nil,
                     error: failure, owed: owner.owed)
    }
}
