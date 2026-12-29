import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Now.swift` | What waits, page delivery and saved reply readings for the phones. Only a change in what waits rings. |

extension ZoneHand {
    static let nowOperation = "what stands now"
    private static let nowNote = "laid.now"
    private static let results: Set<String> = [ForPerson.answer, "delegation_outcome"]

    func pagesWent() {
        pagesAt = Date()
        wake("now")
    }

    func pagesWent(to asked: [String: Date]) {
        pagesAnswered.merge(asked) { max($0, $1) }
        wake("now")
    }

    func layNow(_ road: Road) async throws {
        let last = try road.store.note(Self.nowNote).map { try JSONDecoder().decode(ZoneNow.self, from: Data($0.utf8)) }
        let waits = try await whatWaits(standing: last?.waits)
        guard self.road === road else { return }
        var now = ZoneNow(waits: waits, pages: pagesAt ?? last?.pages,
                          answered: (last?.answered ?? [:]).merging(pagesAnswered) { max($0, $1) })
        now.macName = CopyPlace.macName()
        now.readings = TranscriptsFacade.readings(try await ForPerson.at(sync.dataRoot).matters(), naming: NativeAgentEngine.phoneMessageID)
        guard self.road === road, now != last else { return }
        let body = try ZoneThing.text(now)
        try await road.transport.saveZone([ZoneThing(name: ZoneName.now, kind: .now, pen: .agent, body: body).sealed(with: road.secret)],
                                          in: road.zone, rings: now.waits != last?.waits)
        guard self.road === road else { return }
        try road.store.setNote(Self.nowNote, body)
        await sync.bridge.recordSendResult(operation: Self.nowOperation)
    }

    private func whatWaits(standing last: ZoneNow.Waits?) async throws -> ZoneNow.Waits? {
        let face = await WaitingList.at(sync.dataRoot).current().face
        if let question = face.matters.lazy.compactMap(Self.question).first { return question }
        guard face.isWhole else { return last }
        let news = try await ForPerson.at(sync.dataRoot).news().filter { $0.owes["decide"] == nil }
        guard let newest = news.first(where: { $0.face?.from == "intention" })
            ?? news.first(where: { Self.results.contains($0.face?.from ?? "") }) else { return nil }
        let kind: ZoneNow.Waits.Kind = newest.face?.from == "intention" ? .promise : .result
        let since = NativeTimestampFormat.parseISO8601FractionalFirst(newest.at)
        if let conversation = ForPerson.conversation(newest) {
            var waits = ZoneNow.Waits(kind, at: "chat", conversation, since: since)
            waits.message = AttentionRouter.answerID(newest, in: conversation)
            return waits
        }
        return ZoneNow.Waits(kind, at: "item", newest.id, since: since)
    }

    private static func question(_ matter: WaitingMatter) -> ZoneNow.Waits? {
        let since = NativeTimestampFormat.parseISO8601FractionalFirst(matter.since)
        return switch matter.kind {
        case .approval: ZoneNow.Waits(.question, at: "request", matter.ref, since: since)
        case .inbox: ZoneNow.Waits(.question, at: "item", matter.ref, since: since)
        case .desk: ZoneNow.Waits(.question, at: "desk", matter.ref, since: since)
        case .execution, .agent: ZoneNow.Waits(.question, at: "item", matter.rowID, since: since)
        case .phone: nil
        }
    }
}
