import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `PhonePages.swift` | The agent's pages as this phone holds them, each watched alone: read off the main thread out of the conversation's store, opened only when its seal is new, so one that moved redraws and the others stand; until the first one comes, the pages this phone last kept in one file |

@MainActor
@Observable
final class PhonePages {
    @MainActor
    @Observable
    fileprivate final class Page {
        var found: Found

        init(_ found: Found) { self.found = found }
    }

    fileprivate struct Found: Sendable {
        let id: String
        let seal: String?
        let snapshot: PartFaceSnapshot

        var name: String { ZoneName.page(id) }
    }

    private struct Reading: Sendable {
        var found: [Found] = []
        var gone: Set<String> = []
    }

    private var pages: [String: Page] = [:]
    @ObservationIgnored private var hold: PhoneHand.Hold?
    @ObservationIgnored private var taking: Task<Void, Never>?

    var keys: [String] { Array(pages.keys) }

    var snapshots: [String: PartFaceSnapshot] { pages.mapValues(\.found.snapshot) }

    subscript(id: String) -> PartFaceSnapshot? { pages[id]?.found.snapshot }

    func open(_ next: PhoneHand.Hold?, keptIn file: URL) {
        hold = next
        pages = [:]
        take()
        if next != nil { showKept(in: file) }
    }

    func take(_ names: Set<String>? = nil) {
        guard let hold else { return }
        inTurn { [weak self] in
            guard let self, self.hold?.zone == hold.zone else { return }
            let seals: [String: String] = pages.values.reduce(into: [:]) { $0[$1.found.name] = $1.found.seal }
            do {
                let reading = try await Self.read(names, besides: seals, in: hold)
                if self.hold?.zone == hold.zone { adopt(reading) }
            } catch { NSLog("[PhonePages] the pages on this phone could not be read: %@", error.localizedDescription) }
        }
    }

    func showKept(in file: URL) {
        let zone = hold?.zone
        inTurn { [weak self] in
            guard let self, self.hold?.zone == zone else { return }
            let kept = await Self.kept(in: file, isOver: !pages.isEmpty)
            if self.hold?.zone == zone { adopt(kept) }
        }
    }

    func settled() async { await taking?.value }

    #if DEBUG
    func show(_ snapshot: PartFaceSnapshot, as id: String) {
        adopt(Reading(found: [Found(id: id, seal: nil, snapshot: snapshot)]))
    }
    #endif

    private func inTurn(_ work: @escaping @MainActor () async -> Void) {
        let before = taking
        taking = Task {
            await before?.value
            await work()
        }
    }

    private func adopt(_ reading: Reading) {
        let ids = Set(reading.found.map(\.id)), isLive = reading.found.contains { $0.seal != nil }
        var next = pages.filter { id, page in
            ids.contains(id) || !reading.gone.contains(page.found.name) && !(isLive && page.found.seal == nil)
        }
        for found in reading.found {
            if let page = next[found.id] { page.found = found } else { next[found.id] = Page(found) }
        }
        if next.keys != pages.keys { pages = next }
    }

    @concurrent
    private static func read(_ names: Set<String>?, besides seals: [String: String], in hold: PhoneHand.Hold) async throws -> Reading {
        let things = try names.map { try $0.compactMap(hold.store.thing) } ?? hold.store.things(.page, pen: .agent)
        var reading = Reading()
        let present = Set(things.map(\.name))
        if let names { reading.gone = names.subtracting(present) }
        else if !present.isEmpty { reading.gone = Set(seals.keys).subtracting(present) }
        for thing in things where seals[thing.name] != thing.seal {
            guard thing.kind == .page, thing.pen == .agent, thing.isSealed(with: hold.secret) else { continue }
            do {
                let page = try thing.read(ZonePage.self)
                let snapshot: PartFaceSnapshot
                do { snapshot = try page.snapshot() } catch { snapshot = unreadable(page.id, error) }
                reading.found.append(Found(id: page.id, seal: thing.seal, snapshot: snapshot))
            } catch { NSLog("[PhonePages] a page could not be read: %@", error.localizedDescription) }
        }
        return reading
    }

    @concurrent
    private static func kept(in file: URL, isOver: Bool) async -> Reading {
        if isOver { try? FileManager.default.removeItem(at: file) }
        guard !isOver, let data = try? Data(contentsOf: file),
              let kept = try? JSONDecoder().decode([String: KeptPage].self, from: data) else { return Reading() }
        return Reading(found: kept.compactMap { id, page in
            page.snapshot.map { Found(id: id, seal: nil, snapshot: $0) }
        })
    }

    private struct KeptPage: Decodable {
        let snapshot: PartFaceSnapshot?

        init(from decoder: any Decoder) { snapshot = try? PartFaceSnapshot(from: decoder) }
    }

    nonisolated private static func unreadable(_ id: String, _ error: any Error) -> PartFaceSnapshot {
        PartFaceSnapshot(part: id, version: nil, sourceEpoch: 0, status: .failed, face: nil, error: PartCallError(code: "bad_face",
            message: "This iPhone couldn't read this page: \(error). Update NativeAgent on this iPhone or repair the page on your Mac."), owed: false)
    }
}
