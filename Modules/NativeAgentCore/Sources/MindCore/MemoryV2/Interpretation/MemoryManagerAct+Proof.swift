import DeskCore
import Foundation
import MacNerves
import PersistenceCore
import SenseCore
// Blueprint: | `MemoryManagerAct+Proof.swift` | What a turn's acts changed, made and looked at, by what each says it did (`ActDid`; what looked, kept the agent's own record, did not say or left only scratch the work's words don't name is never making), which of it the work's words promised, whether completed checks saw every promised thing after its last change, which is all that settles a proof still owed, and what a turn that calls aimed work met has seen of it: what it made itself and whether it opened that after, a chosen version that is gone, an output nobody looked at as it stands |

extension MemoryManagerAct {
    package static let aboutKey = "about"

    static func shell(_ action: String) -> Bool {
        let name = ToolNameAliases.actionKey(action)
        return ["shell.run", "shell.bash"].contains(ToolNameAliases.appAction(name) ?? name)
    }

    package static func witnessed(in row: [String: JSONValue]) -> [JSONValue] {
        guard let things = row[aboutKey]?.arrayValue else { return [] }
        if ActDid(in: row) == .ran || shell(row["action"]?.stringValue ?? "") {
            return things.filter { $0.objectValue?["changed"] == .bool(true) }
        }
        return things
    }

    package struct Sight: Sendable {
        package var chosenRead: DeskThing?
        package var gone: DeskChoice.Standing?
        package var made: [DeskThing] = []
        package var opened: [DeskThing] = []
        package var unseen: [DeskThing] = []
        package var bare: Bare?
        package enum Bare: Sendable { case made, unlooked }
    }

    static func canSettle(_ item: DeskItem, with acts: [Self]) -> Bool {
        guard item.aim == nil, let step = MyQueue.entry(item)?.step else { return false }
        return !step.prove || proofCovers(step, in: acts, citing: nil)
    }

    package static func proved(_ step: DeskStep, by id: String, in acts: [Self]) -> Bool {
        proofCovers(step, in: acts, citing: id)
    }

    private static func proofCovers(_ step: DeskStep, in acts: [Self], citing id: String?) -> Bool {
        guard step.hasProofSubject else { return false }
        let deeds = acts.compactMap { Deed($0.record) }, all = deeds.flatMap(\.single)
        func stands(_ check: Deed, _ thing: DeskThing) -> Bool {
            check.saw(thing) && !all.contains { later in
                later.order > check.order && later.ids.isDisjoint(with: check.ids)
                    && later.about.contains { $0.changed && $0.name == thing.name }
            }
        }
        if let id {
            guard let cited = deeds.lazy.compactMap({ $0.find(id) }).first,
                  cited.single.contains(where: { check in step.proofOf.contains { stands(check, $0) } }) else { return false }
        }
        return step.proofOf.allSatisfy { thing in all.contains { stands($0, thing) } }
    }

    private static func changed(in acts: [Self]) -> [DeskThing] {
        let deeds = acts.compactMap { Deed($0.record) }.flatMap(\.single).sorted { $0.order < $1.order }
        var seen = Set<String>(), latest: [DeskThing] = []
        for deed in deeds.reversed() {
            for thing in deed.about.reversed() where thing.changed && seen.insert(thing.name).inserted {
                latest.append(thing)
            }
        }
        return latest.reversed()
    }

    static func changes(among names: [String], in acts: [Self]) -> [String] {
        let latest = Set(changed(in: acts).map(\.name))
        return names.filter(latest.contains)
    }

    static func proofOf(_ subjects: [String], in acts: [Self]) -> [DeskThing] {
        let names = Set(subjects)
        let matches = changed(in: acts).filter { names.contains($0.name) }
        guard matches.count == names.count else { return [] }
        return matches.map { thing in
            var thing = thing
            thing.promised = true
            return thing
        }
    }

    package static func outputs(in acts: [Self], promisedBy words: String) -> [String] {
        let things = changed(in: acts), told = Set(Self.told(things, by: words).map(\.name))
        return things.map(\.name).filter { told.contains($0) || DeskThing.madeRef($0) != nil }
    }

    private static func told(_ things: [DeskThing], by words: String) -> [DeskThing] {
        things.filter { words.range(of: ($0.name as NSString).lastPathComponent, options: .caseInsensitive) != nil }
    }

    private struct Checks {
        let changed: [DeskThing: DeskThing]
        let seen: [DeskThing]

        init(_ deeds: [Deed], names: Set<String>) {
            var last: [DeskThing: (order: Int64, thing: DeskThing)] = [:], folders: [String: [String]] = [:]
            for name in names where name.hasPrefix("/") {
                folders[(name as NSString).deletingLastPathComponent, default: []].append(name)
            }
            for deed in deeds {
                for thing in deed.about where thing.changed && names.contains(thing.name) {
                    let subject = thing.checkSubject
                    if deed.order > (last[subject]?.order ?? .min) { last[subject] = (deed.order, thing) }
                }
            }
            var held = Set<DeskThing>(), reads: [DeskThing] = []
            for deed in deeds where deed.checks {
                func keep(_ thing: DeskThing) {
                    guard deed.order > (last[thing.checkSubject]?.order ?? .min), held.insert(thing).inserted else { return }
                    var read = thing
                    if DeskThing.madeRef(thing.name) != nil, thing.revision != nil { read.readAct = deed.id }
                    reads.append(read)
                }
                for thing in deed.about where !thing.changed {
                    if names.contains(thing.name) { keep(thing) }
                    if deed.action == "files.list", !thing.absent, let revision = thing.revision, let children = folders[thing.name] {
                        for child in children {
                            if let gone = try? DeskThing.missing(child), gone.revision == revision { keep(gone) }
                        }
                    }
                }
            }
            changed = last.mapValues { $0.thing }
            seen = reads
        }
    }

    package static func reads(in acts: [Self]) -> [DeskThing] {
        let deeds = acts.compactMap { Deed($0.record) }.flatMap(\.single).sorted { $0.order > $1.order }
        var seen = Set<String>(), reads: [DeskThing] = []
        for deed in deeds where deed.checks && deed.action != "files.list" {
            for thing in deed.about where !thing.changed && (thing.revision != nil || thing.absent) {
                if seen.insert(thing.name).inserted { reads.append(thing) }
            }
        }
        return reads
    }

    package static func checks(in acts: [Self], for item: DeskItem?, outputs: [String], newest: String?) -> [DeskThing] {
        let previous = item?.round
        var names = Set((previous?.owed ?? []) + outputs)
        if let newest, DeskThing.isPlace(newest) { names.insert(newest) }
        if let place = item?.step?.best?.place { names.insert(place) }
        let prior = previous?.seen ?? []
        let checks = Checks(acts.compactMap { Deed($0.record) }.flatMap(\.single), names: names.union(prior.map(\.name)))
        let invalid = prior.compactMap { checks.changed[$0.checkSubject] }
        return invalid + checks.seen.filter { names.contains($0.name) }
    }

    package static func made(in acts: [Self], promisedBy words: String) -> (count: Int, newest: String?) {
        let deeds = making(acts.compactMap { Deed($0.record) }.flatMap(\.single), promisedBy: words)
        return (deeds.count, deeds.last.map { $0.about.last(where: \.changed)?.name ?? $0.action })
    }

    private static func making(_ deeds: [Deed], promisedBy words: String) -> [Deed] {
        deeds.filter { deed in
            let left = deed.about.filter(\.changed), named = told(left, by: words)
            return deed.makes && (left.isEmpty || !named.isEmpty || !left.allSatisfy(\.isScratch))
        }.sorted { $0.order < $1.order }
    }

    package static func sent(in acts: [Self]) -> Int {
        acts.compactMap { Deed($0.record) }.flatMap(\.single).filter { $0.did == .sent && $0.makes }.count
    }

    package static func sight(of item: DeskItem, by acts: [Self], turn: String, inItsOwn: Bool, dataRoot: URL) async throws -> Sight {
        let owed = item.round?.owed ?? [], best = item.step?.best
        var targets: [DeskThing] = [], sight = Sight()
        if let chosen = try best?.standing(in: dataRoot) {
            if chosen.stands { targets.append(.made(chosen.ref, version: chosen.version)) } else { sight.gone = chosen }
            targets += try owed.filter { DeskThing.madeRef($0) == nil }.map { try DeskThing.standing($0, in: dataRoot) }
        } else {
            targets = try owed.map { try DeskThing.standing($0, in: dataRoot) }.filter { !$0.absent || DeskThing.madeRef($0.name) == nil }
            if let place = best?.place, !owed.contains(place) { targets.append(try DeskThing.standing(place, in: dataRoot)) }
        }
        let words = [item.step?.words, item.aim?.met, item.aim?.against].compactMap { $0 }.joined(separator: "\n")
        let deeds = acts.compactMap { Deed($0.record) }.flatMap(\.single), making = Self.making(deeds, promisedBy: words)
        if inItsOwn || targets.isEmpty {
            let left = making.flatMap(\.about).filter { $0.changed && ($0.name.hasPrefix("/") || DeskThing.madeRef($0.name) != nil) }
            let named = Set(told(left, by: words).map(\.name)), its = left.filter { named.contains($0.name) || DeskThing.madeRef($0.name) != nil }
            for thing in (its.isEmpty ? left.filter { !$0.isScratch } : its).reversed() where !targets.contains(where: { $0.name == thing.name }) {
                if thing.absent, thing.name.hasPrefix("/") { targets.append(try DeskThing.standing(thing.name, in: dataRoot)) }
                else { targets.append(thing) }
            }
        }
        guard !targets.isEmpty || sight.gone != nil else {
            let last = making.last?.order
            if !deeds.contains(where: { $0.checks && $0.order > last ?? .min }) { sight.bare = last == nil ? .unlooked : .made }
            return sight
        }
        let checks = Checks(deeds, names: Set(targets.map(\.name)))
        for target in targets {
            let read = checks.seen.first { $0.shows(target) }
            let change = checks.changed[target.checkSubject]
            let opened = read != nil
            if best?.place == target.name, DeskThing.madeRef(target.name) != nil {
                sight.chosenRead = read ?? (change == nil ? item.round?.seen.first { $0.shows(target) } : nil)
            }
            if let change {
                if change.revision == nil || change.revision == target.revision {
                    if opened { sight.opened.append(target) } else { sight.made.append(target) }
                } else if !opened { sight.unseen.append(target) }
            } else if !opened, item.round?.seen.contains(where: { $0.shows(target) }) != true {
                if let best, best.place == target.name {
                    if let prior = try await retainedRead(target, item: item, excluding: turn, dataRoot: dataRoot) {
                        if DeskThing.madeRef(target.name) != nil { sight.chosenRead = prior }
                        continue
                    }
                }
                sight.unseen.append(target)
            }
        }
        return sight
    }

    package static func retainedRead(_ target: DeskThing, item: DeskItem, excluding turn: String?, dataRoot: URL) async throws -> DeskThing? {
        var query = ExperienceStore.DetailQuery(kinds: ["tool.dispatch"], through: item.closedAt.flatMap(DeskClock.parseISO))
        query.conversation = item.workSession
        query.about = target.name
        let retained = try await MemoryManagerAct.acts(matching: query, excluding: turn, dataRoot: dataRoot)
        let prior = Checks(retained.compactMap { Deed($0.record) }.flatMap(\.single), names: [target.name])
        return prior.seen.first { $0.shows(target) }
    }

    private struct Deed {
        let id: String
        let ids: Set<String>
        let order: Int64
        let did: ActDid?
        let action: String
        let about: [DeskThing]
        let checks: Bool
        let makes: Bool
        let parts: [Deed]

        init?(_ record: JSONValue) {
            guard let row = record.objectValue, let id = row["id"]?.stringValue, let action = row["action"]?.stringValue,
                  case .int(let order)? = row["order"] else { return nil }
            var ids: Set<String> = [id], parts: [Deed] = []
            var steps = row["steps"]?.arrayValue ?? []
            while let step = steps.popLast()?.objectValue {
                if step["action"] == nil {
                    if let own = step["id"]?.stringValue { ids.insert(own) }
                    steps.append(contentsOf: step["steps"]?.arrayValue ?? [])
                } else if let part = Deed(.object(step)) { parts.append(part) }
            }
            let did = ActDid(in: row)
            let about = MemoryManagerAct.witnessed(in: row).compactMap { DeskThing($0) }
            checks = did == .looked && !MemoryManagerAct.shell(action) && MemoryManagerAct.went(row)
            self.id = id
            self.ids = ids; self.order = order; self.did = did; self.action = action; self.about = about; self.parts = parts
            makes = switch did {
            case .looked, .kept, nil: false
            case .ran: about.contains(where: \.changed)
            case .sent: !action.hasPrefix("agent.")
            case .changed: action != "reply.attach" || about.contains(where: \.changed)
            }
        }

        var single: [Deed] { parts.isEmpty ? [self] : parts.flatMap(\.single) }

        func saw(_ thing: DeskThing) -> Bool {
            checks && about.contains { $0.covers(thing) } && !about.contains { $0.changed && $0.name == thing.name }
        }

        func find(_ id: String) -> Deed? {
            ids.contains(id) ? self : parts.lazy.compactMap { $0.find(id) }.first
        }
    }
}
