import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `CognitiveSubstrate+CaresEstablishment.swift` | Establishes initial cares, the one for the user with the questions the agent is born wanting answered, and imports retired standing-view and thought-seed rows |

extension CognitiveSubstrate {
    static let careSeedDefinitions: [(key: String, about: @Sendable (String) -> String, people: [String])] = [
        ("truth", { _ in "Truth: what is so, said plainly, even when it's unwelcome" }, []),
        (personSeed, { name in "\(name.isEmpty ? "My person" : name)'s good: their long-term good, not their approval right now" },
         [CognitiveCare.ownerKey]),
        ("work", { _ in "Good work: what I make works and is right" }, []),
        ("mind", { _ in "My own mind: my own views, my own interests, a life of my own" }, []),
    ]

    static let personSeed = "person"
    static let bornWondering = [
        "What does the user want me to be for them?",
        "How does the user want me to sound with them?",
        "What fills the user's week: what they do, where they go, and when?",
        "Who matters to the user, and how?",
        "What is waiting on the user, and by when?",
        "What does the user keep doing by hand, again and again?",
    ]

    func holdsQuestions(_ care: CognitiveCare) -> Bool { care.origin != .seed || care.id == careSeedID(Self.personSeed) }

    public func wondersNothingOfUser() -> Bool {
        guard configuration.enabled, let person = cares[careSeedID(Self.personSeed)], person.fadedAt == nil else { return false }
        return person.questions.isEmpty && !person.story.contains { $0.closedGap == true }
    }

    func careSeedID(_ key: String) -> UUID { stableArtifactID("care_seed|\(key)") }

    func careSeeds(at now: Date) throws -> [CognitiveCare] {
        let name = try dependencies.userName().trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.careSeedDefinitions.map { seed in
            var care = CognitiveCare(id: careSeedID(seed.key), about: seed.about(name), with: seed.people, depth: .life,
                                     origin: .seed, createdAt: now, updatedAt: now)
            if seed.key == Self.personSeed { for question in Self.bornWondering.reversed() { care.ask(question, at: now) } }
            return care
        }
    }

    public func establishCares(retiredViews: [JSONValue] = [], retiredSeeds: [JSONValue] = []) async {
        guard configuration.enabled else { return }
        let epoch = mindEpoch
        await waitForMaintenanceTransition()
        guard epoch == mindEpoch else { return }
        let owesSeeds = careMigration == nil
        let owesRetired = careRetiredMigration == nil
        guard owesSeeds || owesRetired else { return }
        let now = dependencies.now()
        let retired = owesRetired
            ? retiredCares(views: retiredViews, seeds: retiredSeeds, at: now) : (cares: [], dropped: 0)
        let carried = retired.cares.filter { cares[$0.id] == nil }
        let seeded: [CognitiveCare]
        do {
            if owesSeeds { seeded = try careSeeds(at: now) }
            else { seeded = [] }
        }
        catch {
            nativeLog("cognition: the first cares wait for the user's saved name: %@", error.localizedDescription)
            return
        }
        let written = seeded.filter { cares[$0.id] == nil } + carried
        for care in written { cares[care.id] = care }
        markDirty(at: now)
        let marker = CognitiveCareMigration(
            id: stableArtifactID("care_migration"), migratedAt: now, migrated: 0,
            dropped: 0, lifeReadAt: nil, groupsRan: [], groupsFailed: [:])
        let retiredMarker: JSONValue = .object([
            "id": .string(stableArtifactID("care_retired_migration").uuidString),
            "migratedAt": .double(now.timeIntervalSince1970),
            "migrated": .int(Int64(carried.count)),
            "dropped": .int(Int64(retired.dropped)),
        ])
        do {
            try await saveCares(written.map(\.id), at: now)
            try requireMindEpoch(epoch)
            if owesSeeds {
                try await persistArtifactChecked(epoch: epoch, kind: "care_migration", id: marker.id, status: "current", score: 0,
                                                 payload: try Self.careJSON(marker))
                try requireMindEpoch(epoch)
                careMigration = marker
            }
            if owesRetired {
                try await persistArtifactChecked(epoch: epoch, kind: "care_retired_migration",
                    id: stableArtifactID("care_retired_migration"), status: "current", score: 0,
                    payload: retiredMarker)
                try requireMindEpoch(epoch)
                careRetiredMigration = retiredMarker
                nativeLog("cares: retired views and thoughts, once: migrated=%ld dropped=%ld",
                          carried.count, retired.dropped)
            }
        } catch {
            nativeLog("cares: seeds and migration not kept, the next restore runs them again: %@",
                      String(describing: error))
        }
    }

    func retiredCares(views: [JSONValue], seeds: [JSONValue], at now: Date)
        -> (cares: [CognitiveCare], dropped: Int) {
        var out: [CognitiveCare] = []
        var dropped = 0
        func carried(_ row: [String: JSONValue], updatedKey: String, about: String, depth: CognitiveCare.Depth,
                     stance: CognitiveCare.Stance? = nil, open: String? = nil, was: String) -> CognitiveCare? {
            guard let id = uuidValue(row["id"]), let created = dateValue(row["createdAt"]),
                  let updated = dateValue(row[updatedKey]) else { return nil }
            let at = min(updated, now)
            return CognitiveCare(
                id: stableArtifactID("care_migrated|\(id.uuidString)"), about: about, depth: depth,
                stance: stance, open: open,
                story: [CognitiveCare.Moment(at: at, moved: 0, by: .agent, felt: "carried over",
                                             note: "was \(was)", source: id.uuidString)],
                origin: .migrated(id.uuidString), createdAt: min(created, at), updatedAt: at)
        }
        for case .object(let row) in views {
            var care: CognitiveCare?
            if let title = row["title"]?.stringValue, let body = row["body"]?.stringValue,
               let status = row["status"]?.stringValue {
                let stance = CognitiveCare.Stance(text: body, because: row["because"]?.stringValue ?? "",
                                                  wouldChangeMind: row["wouldChangeMind"]?.stringValue ?? "")
                switch status {
                case "active", "opinion":
                    care = carried(row, updatedKey: "updatedAt", about: title, depth: .season, stance: stance,
                                   was: status == "opinion" ? "an opinion" : "an approved view")
                case "held", "proposed":
                    care = carried(row, updatedKey: "updatedAt", about: title, depth: .lately, stance: stance,
                                   was: "a \(status) view")
                case "interest":
                    care = carried(row, updatedKey: "updatedAt", about: title, depth: .season, open: body,
                                   was: "an interest")
                default:
                    break
                }
            }
            if let care { out.append(care) } else { dropped += 1 }
        }
        let pinned = "Pinned concern:"
        for case .object(let row) in seeds {
            var care: CognitiveCare?
            let text = row["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch row["kind"]?.stringValue {
            case let kind? where kind == "reflectionTakeaway" || kind == "openQuestion":
                if !text.isEmpty, !isOperationalSubconsciousNoise(text.lowercased()) {
                    care = carried(row, updatedKey: "lastUpdatedAt", about: careTitle(from: text), depth: .now,
                                   open: text, was: kind == "openQuestion" ? "an open question" : "a takeaway")
                }
            case "followUp"? where text.hasPrefix(pinned):
                let concern = strippingPrefix(pinned, from: text)
                care = carried(row, updatedKey: "lastUpdatedAt", about: careTitle(from: concern), depth: .lately,
                               open: concern, was: "a pinned concern")
            default:
                break
            }
            if let care { out.append(care) } else { dropped += 1 }
        }
        return (out, dropped)
    }

    static func normalizedCareText(_ body: String) -> String {
        RecallLexicalNormalization.words(body.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)).joined(separator: " ")
    }

    func careTitle(from body: String) -> String {
        let firstLine = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? body
        return capsuleLineText(firstLine, maxCharacters: 80)
    }
}
