import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+CareMove.swift` | `CognitiveSubstrate`: the agent moves a care of its own: asks, answers, folds or rests a question, closes one and asks the next, changes stance, or lets the care go with its story kept; the same call again returns the care as it stands |

extension CognitiveSubstrate {
    public func moveOwnCare(_ move: CognitiveCareMove) async throws -> CognitiveCareMove.Outcome? {
        let identity = move.identity
        let epoch = mindEpoch
        var closing: UUID?
        while true {
            await waitForMaintenanceTransition()
            try requireMindEpoch(epoch)
            do { return try await moveOwnCare(move, as: identity, closing: &closing) }
            catch is CognitiveCareMoved { continue }
        }
    }

    private func moveOwnCare(_ move: CognitiveCareMove, as identity: UUID, closing: inout UUID?) async throws -> CognitiveCareMove.Outcome? {
        guard configuration.enabled, move.changesQuestionOrStance || move.letsGo else { return nil }
        if let made = cares.values.first(where: { $0.story.contains { $0.move == identity } }) {
            return CognitiveCare.survivorID(for: made.id, among: cares).flatMap { cares[$0] }.map { ($0, false, nil) }
        }
        let generation = caringAppraisalGeneration
        let words = move.care.trimmedNonEmpty
        let holder = ownCare(named: words, attended: move.attended, forPerson: move.stance == nil)
        let closes = move.answered != nil || move.rests
        let target: CognitiveCareJudgment.Target
        var next = move.question
        if let holder {
            if move.letsGo { return try await letCareGo(holder, move: move, identity: identity) }
            target = .existing(holder.id)
            let open = holder.questions
            let repeated = next.flatMap(holder.openQuestion(saying:))
            if let repeated { next = repeated.text }
            if closes, move.which != nil || next != nil || !open.isEmpty {
                let named = if let closing { open.first { $0.id == closing } }
                    else { Self.careQuestion(named: move.which, repeated: repeated, on: holder) }
                guard let named else { throw CognitiveCareMoveRefusal.whichQuestion(holder.questionsTold) }
                if named == repeated {
                    guard !move.folds, move.outside == nil else { throw CognitiveCareMoveRefusal.sameQuestion(named.told) }
                    next = nil
                }
                closing = named.id
            }
        } else if closes || move.letsGo {
            if let words { throw CognitiveCareMoveRefusal.noCare(words) }
            return nil
        } else if let about = words ?? next.map({ careTitle(from: $0) }) {
            target = .new(about: String(about.prefix(CognitiveCare.aboutCharacters)), between: false)
        } else { return nil }
        var judgment = CognitiveCareJudgment(
            target: target, moved: move.rests ? -Self.inwardCareMove : Self.inwardCareMove, by: .agent, felt: move.felt,
            note: move.note, open: next, closes: move.answered != nil,
            stance: move.stance.map { CognitiveCare.Stance(text: $0, because: move.because ?? "", wouldChangeMind: "") },
            acted: move.answered != nil ? true : nil, understood: move.answered)
        judgment.rests = move.rests ? true : nil
        judgment.outside = move.outside
        if move.folds { judgment.folding = holder?.questions.map(\.id) }
        judgment.closing = closing
        judgment.move = identity
        let provenance = CognitiveCareProvenance(speaker: CognitiveCare.ownerKey, trusted: true,
            appAuthored: true, source: move.source, at: dependencies.now())
        do {
            let saved = try await applyCareJudgments([judgment], provenance: provenance, generation: generation, aside: true)
            return saved.first.flatMap { cares[$0] }.map { ($0, true, nil) }
        } catch let failure as CognitiveCareMove.SelfFailure {
            guard let care = cares[failure.id] else { throw failure }
            return (care, true, failure.detail)
        }
    }

    private func ownCare(named words: String?, attended: UUID?, forPerson: Bool) -> CognitiveCare? {
        if let words {
            let key = Self.normalizedCareText(words)
            let named = cares.values.filter { $0.origin != .seed && Self.normalizedCareText($0.about) == key }
            let found = named.filter { $0.fadedAt == nil }.max { $0.updatedAt < $1.updatedAt } ?? named.max { $0.updatedAt < $1.updatedAt }
            if let found { return CognitiveCare.survivorID(for: found.id, among: cares).flatMap { cares[$0] } }
            guard forPerson, let person = cares[careSeedID(Self.personSeed)] else { return nil }
            let names = ["the user", person.about, String(person.about.prefix { $0 != ":" })]
            return names.map(Self.normalizedCareText).contains(key) ? person : nil
        }
        if let attended, let id = CognitiveCare.survivorID(for: attended, among: cares) { return cares[id] }
        return caresPressing(for: nil, at: dependencies.now()).first { $0.pressure > 0 && $0.care.origin != .seed }?.care
    }

    private static func careQuestion(named words: String?, repeated: CognitiveCare.Question?, on care: CognitiveCare) -> CognitiveCare.Question? {
        let open = care.questions
        guard let words else { return repeated ?? (open.count == 1 ? open.first : nil) }
        if let exact = care.openQuestion(saying: words) { return exact }
        if let number = Int(words.trimmingCharacters(in: CharacterSet(charactersIn: "#. "))) {
            return number > 0 && number <= open.count ? open[number - 1] : nil
        }
        let key = normalizedCareText(words)
        let part = open.filter { !key.isEmpty && normalizedCareText($0.text).contains(key) }
        return part.count == 1 ? part.first : nil
    }

    private func letCareGo(_ held: CognitiveCare, move: CognitiveCareMove, identity: UUID) async throws -> CognitiveCareMove.Outcome? {
        guard held.origin != .seed else { throw CognitiveCareMoveRefusal.root(held.about) }
        let now = dependencies.now()
        let gone = try await settleCares(at: now) { cares, _ in
            guard var care = cares[held.id], care.letGo == nil else { return [] }
            let open = care.questions
            var moment = CognitiveCare.Moment(at: now, moved: 0, by: .agent, felt: CognitiveCare.letGoFelt,
                note: move.because.trimmedNonEmpty ?? "let go: \(care.about)", source: move.source, closedGap: open.isEmpty ? nil : true)
            moment.move = identity
            moment.closed = open.isEmpty ? nil : open
            care.record(moment) {
                $0.questions = []
                $0.fadedAt = now
            }
            cares[care.id] = care
            return [care.id]
        }
        if !gone.isEmpty {
            await recordReceipt(kind: "cares.let_go", payload: .object([
                "care": .string(held.id.uuidString), "source": .string(move.source),
            ]))
        }
        return cares[held.id].map { ($0, !gone.isEmpty, nil) }
    }
}
