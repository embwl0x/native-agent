import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
import Synchronization
// Blueprint: | `SessionStrand+Told.swift` | `Told`: what every moment of one conversation comes to in other rooms, held beside its rows: a moment is told again only when its own rows, the conversation's name or door, a contact's name or the trust in who steered it differ (`Look`), and the next revision of the conversation begins with what stood. `Company`: whom the user trusts and what they are called, asked once for each one met while one opening is read |

extension SessionStrand {
    struct Look: Equatable, Sendable {
        let name: String?
        let kind: ChatThreadKind
        let usersDoor: Bool
        let trusted: Set<String>
        let names: [String: String]
    }

    struct Told: Sendable {
        typealias Made = (basis: SettledMoment.Basis, unit: Unit?)

        let owner: String?
        let others: Set<String>
        let named: Bool
        let runs: Set<String>
        var look: Look?
        private(set) var made: [String: Made] = [:]
        private(set) var units: [Unit] = []

        init(_ moments: [SettledMoment], owner: String?) {
            self.owner = owner
            others = moments.reduce(into: []) { $0.formUnion($1.provenance.others(than: owner)) }
            named = moments.contains { $0.provenance.askers.contains(.agent) }
            runs = moments.reduce(into: []) { $0.formUnion($1.runs) }
        }

        func holding(_ moments: [SettledMoment]) -> Told {
            var held = self
            let kept = Set(moments.map(\.run))
            held.made = made.filter { kept.contains($0.key) }
            held.units = []
            return held
        }

        mutating func tell(_ moments: [SettledMoment], as look: Look, after held: [String: Made], fresh: [Unit]) {
            let fresh = Dictionary(fresh.map { ($0.index, $0) }) { first, _ in first }
            for moment in moments {
                if let same = held[moment.run], same.basis == moment.basis { made[moment.run] = same }
                else { made[moment.run] = (basis: moment.basis, unit: fresh[moment.index]) }
            }
            units = moments.compactMap { made[$0.run]?.unit }
            self.look = look
        }
    }

    struct Company {
        private let dataRoot: URL
        private var trust: [String: Bool] = [:]
        private var contacts: [String: String]?
        private(set) var asking: UInt64 = 0

        init(_ dataRoot: URL) { self.dataRoot = dataRoot }

        mutating func trusted(among others: Set<String>) -> Set<String> {
            let unmet = others.filter { trust[$0] == nil }
            if !unmet.isEmpty {
                let start = DispatchTime.now().uptimeNanoseconds
                let read = PeerDataTaint.readTrust(dataRoot, unmet.sorted())
                for other in unmet { trust[other] = MomentProvenance.words(of: [other], standBy: read) }
                asking += DispatchTime.now().uptimeNanoseconds - start
            }
            return others.filter { trust[$0] == true }
        }

        mutating func names() -> [String: String] {
            if let contacts { return contacts }
            let start = DispatchTime.now().uptimeNanoseconds
            let read = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot)
            contacts = read
            asking += DispatchTime.now().uptimeNanoseconds - start
            return read
        }
    }

    func told(_ standing: StandingTranscript, of member: Member, among company: inout Company) throws -> Told {
        let moments = try standing.moments
        let held = standing.telling.withLock { $0 }.flatMap { $0.told.owner == owner ? $0 : nil }
        var told = if let held, held.isNow { held.told } else { Told(moments, owner: owner) }
        let look = Look(name: member.name, kind: member.kind, usersDoor: member.usersDoor, trusted: company.trusted(among: told.others),
                        names: told.named ? company.names() : [:])
        guard told.look != look else { return told }
        let before: [String: Told.Made] = held.flatMap { $0.told.look == look ? $0.told.made : nil } ?? [:]
        let fresh = moments.filter { before[$0.run]?.basis != $0.basis }
        told.tell(moments, as: look, after: before, fresh: try units(fresh, of: member, names: look.names, among: &company))
        let made = told
        standing.telling.withLock { $0 = (told: made, isNow: true) }
        return made
    }

    func units(_ moments: [SettledMoment], of member: Member, whole: Bool = false, names called: [String: String]? = nil,
               among company: inout Company) throws -> [Unit] {
        guard !moments.isEmpty else { return [] }
        let others = moments.map { $0.provenance.others(than: owner) }
        let trusted = company.trusted(among: others.reduce(into: []) { $0.formUnion($1) })
        let names = called ?? (moments.contains { $0.provenance.askers.contains(.agent) } ? company.names() : [:])
        let title = member.name.map { SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize($0), 80) }.flatMap { $0.isEmpty ? nil : $0 }
        return try zip(moments, others).compactMap { moment, others in
            let words = others.isSubset(of: trusted), askers = moment.provenance.askers, persons = moment.provenance.persons
            let withUser = member.usersDoor ? !askers.contains(.agent) : !persons.isEmpty && persons.count == askers.count
            if words, withUser || whole {
                let address = askers.contains(.agent) ? "[" + who(moment, in: member, title: title, names: names) + "] " + member.address : member.address
                let rows = try SettledMoment.room(moment.rows, settled: whole).rows.map { $0.addressed(address) }
                return Unit(conversation: member.id, index: moment.index, rows: rows, runs: moment.runs, at: moment.at,
                            opened: member.usersDoor ? moment.opened : nil, settled: moment.at)
            }
            let audience = who(moment, in: member, title: words ? title : nil, names: names)
            guard var line = try moment.line(who: audience, words: words, names: names)?.addressed("[" + audience + "] ") else { return nil }
            if words, member.usersDoor, moment.answered, let last = moment.rows.last, last.role == "assistant",
               let shown = try SessionHistoryPromptRenderer.renderable(last, names: names) {
                line.foldedReply = LaidHistory.Speech.Utterance(last, shown: shown)
            }
            return Unit(conversation: member.id, index: moment.index, rows: [line], runs: moment.runs, at: moment.at, settled: moment.at)
        }
    }

    private func who(_ moment: SettledMoment, in member: Member, title: String?, names: [String: String]) -> String {
        if member.id == Attention.stream, moment.provenance.askers.allSatisfy({ $0 == .itself }) { return "A thought of mine" }
        if moment.provenance.askers.contains(.agent) || member.kind.isPeerConversation {
            let source = moment.rows.lazy.compactMap { $0.row.line.source }.first
            let name = source.flatMap { names[$0] }.map { SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize($0), 60) }
            if let name { return "With agent “" + name + "”" }
            return "With another agent" + (title.map { " in “" + $0 + "”" } ?? "")
        }
        if member.kind.isOwnWork { return "My own work" + (title.map { " “" + $0 + "”" } ?? "") }
        if member.usersDoor { return "With the user" + (title.map { " in “" + $0 + "”" } ?? "") }
        return "In " + (title.map { "“" + $0 + "”" } ?? "another conversation")
    }
}
