import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Pages.swift` | The agent's pages laid for the phones, each its own thing: written when its own reading moved and at no other time, only while a phone looks, when one asks for them once, or for the Doctor's repair, which writes them all; one that left the Mac is taken out, and none rings |

extension ZoneHand {
    struct PagesOwed {
        var asked: [String: Date] = [:]
        var isRepair = false

        mutating func add(_ other: Self) {
            asked.merge(other.asked) { max($0, $1) }
            isRepair = isRepair || other.isRepair
        }
    }

    private static let pageNote = "laid.page."

    func owePages(_ owed: PagesOwed) {
        pagesOwed.add(owed)
        wake("pages")
    }

    func pageMoved() {
        if sync.phonesLooking.isAny { wake("pages") }
    }

    func layPages(_ road: Road) async throws {
        let owed = pagesOwed
        guard owed.isRepair || !owed.asked.isEmpty || sync.phonesLooking.isAny else { return }
        pagesOwed = PagesOwed()
        do {
            try await layPages(all: owed.isRepair, road)
            if !owed.asked.isEmpty { pagesWent(to: owed.asked) }
        } catch {
            pagesOwed.add(owed)
            throw error
        }
    }

    private func layPages(all isRepair: Bool, _ road: Road) async throws {
        let owner = try sync.owner, areAllNamed = await owner.pages.catalog != nil
        let pages = await owner.pageFaces(), studio = MakeStudio(dataRoot: sync.dataRoot)
        guard self.road === road else { throw CancellationError() }
        let laid = Dictionary(uniqueKeysWithValues: try road.store.notes(Self.pageNote).map { (String($0.key.dropFirst(Self.pageNote.count)), $0.value) })
        var things: [(id: String, thing: ZoneThing, mark: String)] = []
        for (id, snapshot) in pages.sorted(by: { $0.key < $1.key }) {
            if !isRepair, let revision = snapshot.pageRevision, laid[id] == revision { continue }
            let body = try await PhonePageBody.make(id, snapshot, studio: studio)
            let mark = (body.isWhole ? snapshot.pageRevision : nil) ?? SHA256Hex.of(utf8: body.text)
            guard isRepair || laid[id] != mark else { continue }
            things.append((id, ZoneThing(name: ZoneName.page(id), kind: .page, pen: .agent, body: body.text).sealed(with: road.secret), mark))
        }
        let gone = areAllNamed ? laid.keys.filter { pages[$0] == nil } : []
        guard !things.isEmpty || !gone.isEmpty else { return }
        try await savePages(things, removing: gone, road)
        await sync.bridge.recordSendResult(operation: Self.pagesOperation)
    }

    private func savePages(_ things: [(id: String, thing: ZoneThing, mark: String)], removing gone: [String], _ road: Road) async throws {
        var rest = things[...], leaving = gone
        while !rest.isEmpty || !leaving.isEmpty {
            var size = 0, count = 0
            for page in rest {
                size += page.thing.body.utf8.count
                guard count == 0 || size < 1_200_000 else { break }
                count += 1
            }
            let batch = Array(rest.prefix(count))
            try await road.transport.saveZone(batch.map { $0.thing }, removing: leaving.map(ZoneName.page), in: road.zone)
            guard self.road === road else { throw CancellationError() }
            var notes: [(String, String?)] = batch.map { (Self.pageNote + $0.id, $0.mark) }
            for id in leaving { notes.append((Self.pageNote + id, nil)) }
            try road.store.setNotes(notes)
            rest = rest.dropFirst(count)
            leaving = []
        }
    }
}
