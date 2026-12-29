import MindCore
import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `NativeCognitionRuntime+StudioWander.swift` | An hour of the agent's own: offered while the user is away, to the own thing in hand or, with empty hands, only if the turn chooses a care, and over when they are back |

extension NativeCognitionRuntime {
    private static let hourTouchLift = 0.15

    func senseHour(_ edge: Experience? = nil) async {
        while let held = sourceWakes.hourReading {
            await held.park()
            if Task.isCancelled { return }
        }
        let held = ScopedWaiter()
        sourceWakes.hourReading = held
        defer {
            sourceWakes.hourReading = nil
            held.resume()
        }
        guard !isAdmissionClosed, !Task.isCancelled, mindStarted,
              StudioWanderLane.resolveInstallation(dataRoot: dataRoot),
              let presence = PersonPresence.read(dataRoot: dataRoot, now: now()).transition, !presence.here else { return }
        do {
            let at = now(), calendar = Calendar.current
            if let edge {
                guard let edgeAt = NativeTimestampFormat.parseISO8601FractionalFirst(edge.at) else { throw CocoaError(.coderReadCorrupt) }
                guard calendar.isDate(edgeAt, inSameDayAs: at) else { return }
            }
            guard let hour = calendar.dateInterval(of: .hour, for: at) else { throw CocoaError(.coderReadCorrupt) }
            guard try !isMyNight(at) else { return }
            let once = "hour:\(Int(hour.start.timeIntervalSince1970))"
            let store = ExperienceStore.at(dataRoot)
            let offered = try await store.experience(Happening.id(once: once))
            if offered != nil, try await store.experience(Happening.id(once: once + ":alone")) != nil { return }
            let named = offered?.happening?.care.flatMap(UUID.init(uuidString:))
            guard offered == nil || named != nil else { return }
            let inHand = try await MindStream.ownInHand(dataRoot: dataRoot)
            guard inHand?.going != true else { return }
            var from: UUID?
            for id in inHand?.cares ?? [] where from == nil {
                if let care = await substrate.liveCare(id), care.isHeldAlone { from = care.id }
            }
            let taken = try await StudioWanderLane.taken(dataRoot: dataRoot, now: at, checking: offered?.id)
            guard !taken.claimed, taken.today < OwnWork.current.hours,
                  let (selected, touch, again) = try await hourChoice(holding: named ?? from, opened: taken.opened, free: inHand == nil) else { return }
            guard var needs = try await restReading(at: at).objectValue else { throw CocoaError(.coderReadCorrupt) }
            needs["hoursSinceHour"] = taken.hour.map { JSONValue.double(max(0, at.timeIntervalSince($0)) / 3600) } ?? JSONValue.null
            let rest = JSONValue.object(needs)
            let body = await organismSnapshot()
            let curiosity: JSONValue = body.enabled
                ? .double(min(1, body.chemicalState.curiosity + Self.hourTouchLift * touch)) : .null
            let away = Int64(presence.since.timeIntervalSince1970.rounded(.down))
            var facts: [String: JSONValue] = ["rest": rest, "curiosity": curiosity, "touch": .double(touch), "awaySince": .int(away)]
            if let again {
                let move = JSONValue.string(again.move.uuidString)
                if offered == nil || Self.offeredTry(offered?.happening) == move { facts["again"] = move }
            }
            if let edge { facts["edge"] = .string(edge.id) }
            if let offered, try !Self.hourMatures(offered, rest: rest, curiosity: curiosity, awaySince: away) { return }
            let shows = try JSONValue.object(facts).serialize(pretty: false)
            if named == nil && from == nil {
                let current = try await MindStream.ownInHand(dataRoot: dataRoot)
                guard current?.going != true, current?.cares == inHand?.cares else { return }
            }
            guard let currentCares = await substrate.livedCares(),
                  let care = currentCares.first(where: { $0.id == selected && $0.isHeldAlone }),
                  !isAdmissionClosed, !Task.isCancelled,
                  taken.today < OwnWork.current.hours, StudioWanderLane.resolveInstallation(dataRoot: dataRoot),
                  let current = PersonPresence.read(dataRoot: dataRoot, now: now()).transition,
                  !current.here, current.since == presence.since,
                  calendar.dateInterval(of: .hour, for: now())?.start == hour.start else { return }
            let happening = Happening(.`self`, subject: "hour", door: Happening.hourDoor, who: "self",
                words: "An hour of my own, for: " + care.about,
                once: offered == nil ? once : once + ":alone", care: care.id.uuidString, shows: shows, matures: offered?.id)
            await Attention.post(happening, dataRoot: dataRoot).value
        } catch is CancellationError {
            return
        } catch {
            nativeLog("cognition: an hour of its own could not be offered: %@", error.localizedDescription)
        }
    }

    static func offeredTry(_ hour: Happening?) -> JSONValue? {
        guard let shows = hour?.shows else { return nil }
        return try? JSONValue.parse(Data(shows.utf8)).objectValue?["again"]
    }

    private func hourChoice(holding held: UUID?, opened: [String: Date], free: Bool) async throws -> (UUID, Double, CognitiveCare.NextTry?)? {
        let eligible = try await substrate.caresForHour(holding: held, opened: opened)
        guard let first = eligible.first else { return nil }
        if held != nil { return (first.care.id, first.touch ?? 0, free ? first.care.again : nil) }
        let uses = try await usage(on: eligible.map(\.care))
        let choices = eligible.map { candidate -> JSONValue in
            let care = candidate.care
            let (hits, passed) = uses[care.id] ?? (0, 0)
            let changes = care.hourChanges
            let magnitude = care.story.reduce(0.0) { $0 + abs($1.moved) }
            var fields: [String: JSONValue] = [
                "id": .string(care.id.uuidString), "about": .string(care.about),
                "questions": .array(care.questions.map { .string($0.id.uuidString) }),
                "touch": candidate.touch.map(JSONValue.double) ?? .null,
                "freshAt": changes.freshAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                "changed": .bool(changes.changed), "inHand": .bool(!free),
                "elapsed": .double(candidate.elapsed), "magnitude": .double(magnitude),
                "folded": .double(care.folded?.magnitude ?? 0),
                "hits": .int(Int64(hits)), "tries": .int(Int64(hits + passed))
            ]
            if free, let again = care.again { fields["again"] = .string(again.question.uuidString) }
            return .object(fields)
        }
        let epoch = await substrate.forgettingEpochs().mind
        guard let id = try await TurnWeigh.chooseHour(choices, free: free, dataRoot: dataRoot, epoch: epoch) else { return nil }
        guard let chosen = eligible.first(where: { $0.care.id == id }) else {
            throw PersistenceCoreError.ioFailure("chooseHour returned a care outside the offer.")
        }
        return (id, chosen.touch ?? 0, free ? chosen.care.again : nil)
    }

    static func hourMatures(_ offered: Experience, rest: JSONValue, curiosity: JSONValue, awaySince: Int64) throws -> Bool {
        guard let shows = offered.happening?.shows, let was = try JSONValue.parse(Data(shows.utf8)).objectValue,
              let since = was["awaySince"]?.numberValue(coercingStrings: false, finiteOnly: true), Double(awaySince) == since,
              let minutes = rest.objectValue?["awayMinutes"]?.numberValue(coercingStrings: false, finiteOnly: true), minutes >= 30
        else { return false }
        let before = was["rest"]?.objectValue?["awayMinutes"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0
        let rose = (curiosity.numberValue(coercingStrings: false, finiteOnly: true) ?? 0)
            > (was["curiosity"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0)
        return before < 30 || rose
    }

    static func hourAlone(_ happenings: [Experience], dataRoot: URL, at: Date) throws -> Bool {
        guard let hour = happenings.last(where: { $0.happening?.isHour == true }),
              let offered = DeskClock.parseISO(hour.at), Calendar.current.isDate(offered, inSameDayAs: at),
              let shows = hour.happening?.shows,
              let since = try JSONValue.parse(Data(shows.utf8)).objectValue?["awaySince"]?.numberValue(coercingStrings: false, finiteOnly: true),
              let presence = PersonPresence.read(dataRoot: dataRoot, now: at).transition, !presence.here else { return false }
        return presence.since.timeIntervalSince1970.rounded(.down) == since
    }

    public static let studioWanderSurface = ProviderSurfaceGroups.hourSurface
}
