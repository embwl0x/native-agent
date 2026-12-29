import Foundation
import SenseCore
import NativeAgentShared
// Blueprint: | `DeskItem+OwnThing.swift` | An own thing: the cares it grew from, whether the agent let it go in a round of its own, its time ran out or the user refused it, when a second empty round lets it go and the results to open |

extension DeskItem {
    package static let ranDry = "Two rounds in a row brought me no further, so I let it go."

    package var cares: [UUID] {
        (pursuit?.evidence.citations ?? []).compactMap { if case .care(let id) = $0 { UUID(uuidString: id) } else { nil } }
    }

    package var refusedByUser: Bool { isPursuit && status == .canceled && !endedInOwnRound && !ranOut }

    private var ranOut: Bool {
        guard let ends = step?.ends.endsAt, let closed = closedAt.flatMap(DeskClock.parseISO) else { return false }
        return closed >= ends
    }

    package var endedInOwnRound: Bool {
        guard let closedAt, let round else { return false }
        return round.at >= closedAt
    }

    func runsDry(_ round: DeskRound) -> Bool {
        func empty(_ round: DeskRound?) -> Bool { round?.outcome == .nothing && round?.behind == nil && round?.quietTurn == nil }
        return isPursuit && empty(self.round) && empty(round)
    }

    package func resultExchange(_ answer: String) -> String {
        answer.contains("/") ? answer : workSession + "/" + answer
    }

    mutating func finishPiece(_ op: DeskOp) {
        guard isPursuit, status == .done, case .made(let ref, let version)? = step?.best else { return }
        var piece = DeskThing.made(ref, version: version)
        if let read = op.chosenRead, read.shows(piece) { piece.readAct = read.readAct }
        pursuit?.finished = piece
    }

    package var noticePrefix: String { "desk_notify:" + handle + ":" }

    package var choice: DeskChoice? {
        if let piece = pursuit?.finished, let ref = DeskThing.madeRef(piece.name), let number = piece.revision,
           let version = Int(exactly: number), version > 0 { return .made(ref: ref, version: version) }
        return step?.best
    }

    static func ownerExchange(_ turn: String, in root: URL) async throws -> String? {
        guard let heard = try await ExperienceStore.at(root).experience(turn), heard.kind == .heard,
              heard.attribution?.speaker == .owner,
              let origin = heard.evidence.first(where: { $0.source.hasPrefix(Matter.conversations) }) else { return nil }
        let session = String(origin.source.dropFirst(Matter.conversations.count))
        guard session.hasSuffix(".jsonl") else { return nil }
        return String(session.dropLast(".jsonl".count)) + "/" + origin.id
    }

    package func continuationExchange(in root: URL) async throws -> String? {
        if let exchange = pursuit?.continuedIn { return exchange }
        var tried = Set<String>()
        for ref in refs.reversed() {
            guard case .step(let step) = ref.kind, let turn = step.heardIn?.turn, tried.insert(turn).inserted else { continue }
            if let exchange = try await Self.ownerExchange(turn, in: root) { return exchange }
        }
        return nil
    }

    package var results: [DeskChoice] {
        if case .made(let ref, let version)? = choice { return [.made(ref: ref, version: version)] }
        return roundResults
    }

    package var roundResults: [DeskChoice] {
        var places = round?.outputs ?? []
        if let thing = round?.left?.thing { places.append(thing) }
        var seen = Set<String>()
        return places.filter { DeskThing.isPlace($0) && seen.insert($0).inserted }.map(DeskChoice.words)
    }

    package func fileResult(_ path: String) -> String {
        handle + "/" + SHA256Hex.of(utf8: path)
    }
}
