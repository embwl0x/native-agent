import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AttentionRouter+HeldDelivery.swift` | Watch what is owed, what is in front and whether the user is here; release ForPerson's owed deliveries, the answers one phone alert can tell together, let go what the user has read past or a newer note replaced while it was held and retain failed observation results |

extension AttentionRouter {
    public func watch() async {
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let matters = await ForPerson.at(dataRoot).changes()
        let changes = Task { for await _ in matters { signal.yield(()) } }
        let center = NotificationCenter.default
        let senses = [
            center.addObserver(for: Unasked.Changed.self) { _ in signal.yield(()) },
            center.addObserver(for: MacPersonInput.PresenceChanged.self) { _ in signal.yield(()) },
            center.addObserver(for: InFront.DidChange.self) { _ in signal.yield(()) },
            center.addObserver(for: PhonesLooking.DidChange.self) { _ in signal.yield(()) },
        ]
        defer {
            changes.cancel()
            for sense in senses { center.removeObserver(sense) }
        }
        MacPersonInput.start()
        for await _ in signals {
            guard !stopped, !Task.isCancelled else { return }
            do { try await notice() } catch { await keep(error, "What was on the screen was not kept as seen") }
            do { try await withdraw() } catch { await keep(error, "A banner or a phone alert still shows what the user knows") }
            do { _ = try await release() } catch { await keep(error, "Delivery remains owed") }
        }
    }

    private func keep(_ error: any Error, _ failing: String) async {
        guard !(error is CancellationError) else { return }
        let failed = Experience(id: "attention.delivery.watch:" + UUID().uuidString.lowercased(), kind: .run,
            outcome: .init(domain: "attention.delivery.watch", status: "failed", effects: .unknown),
            face: .init(words: failing + ": " + error.localizedDescription
                + ". Repair the named door or experience store; its next change reopens observation.", artifacts: []))
        await ExperienceStore.record(dataRoot, failed.id, [.begin(failed)]).value
    }

    public static func hasHeld(dataRoot: URL) async throws -> Bool {
        try await !ForPerson.at(dataRoot).owed().isEmpty
    }

    static func held(_ matter: Experience, at date: Date, dataRoot: URL) throws -> Date? {
        if matter.face?.row?.tone == .failed { return nil }
        if matter.notice == .requested,
           matter.owes.count == 1 || matter.face?.from == timed || matter.evidence.contains(where: { $0.source == Unasked.Scheduled.evidence }) {
            return nil
        }
        return try quietHoursEnd(at: date, dataRoot: dataRoot)
    }

    static let chatPost = "chat.post:"
    private static let promised: Set<String> = [timed, answer, "bot_condition"]

    private static func isReplaced(_ matter: Experience, among matters: [Experience]) -> Bool {
        guard matter.notice != .requested, matter.owes["decide"] == nil, let face = matter.face, face.row?.tone != .failed,
              let from = face.from, !promised.contains(from),
              matter.evidence.contains(where: { $0.source != NativeAgentNotifications.soundEvidence }) else { return false }
        let kind = matter.id.prefix(while: { $0 != ":" }) + ":"
        return matters.contains { later in
            later.at > matter.at && later.notice == matter.notice && later.id.hasPrefix(kind) && later.face?.from == from && later.evidence == matter.evidence
        }
    }

    func visitDoor(_ matter: Experience) -> Door? {
        guard let made = NativeTimestampFormat.parseISO8601FractionalFirst(matter.at) else { return nil }
        let phone = delivery.phoneReturned() ?? .distantPast
        let returnToMac = MacPersonInput.presenceChange()
        let mac = returnToMac.flatMap { $0.here ? $0.since : nil } ?? .distantPast
        let here: Door = phone > mac ? .phone : .mac
        guard max(mac, phone) > made, matter.owes[here.key]?.phase.isSettled == false else { return nil }
        return here
    }

    public func release(retrying: Bool = false) async throws -> Int {
        while let releasing {
            try Task.checkCancellation()
            await releasing.park()
        }
        guard !stopped, !Task.isCancelled else { throw CancellationError() }
        releasing = ScopedWaiter()
        defer { releasing?.resume(); releasing = nil }
        var seen = Set<String>(), released = 0, failures: [String] = []
        let forPerson = ForPerson.at(dataRoot)
        let owed = try await forPerson.owed(retrying: retrying)
        guard !owed.isEmpty else { return 0 }
        let matters = try await forPerson.matters()
        var ready: [Experience] = [], visits: [Door: [Experience]] = [:]
        for (matter, _) in owed where seen.insert(matter.id).inserted {
            try Task.checkCancellation()
            do {
                guard try Unasked.current(matter, at: dataRoot) else {
                    try await forPerson.retireNotice(matter)
                    continue
                }
                let isBehind = await forPerson.isBehind(matter)
                if try !isBehind && Self.held(matter, at: Date(), dataRoot: dataRoot) != nil { continue }
                guard isBehind || Self.isReplaced(matter, among: matters) else {
                    if case .onReturn = matter.notice {
                        if let door = visitDoor(matter) { visits[door, default: []].append(matter) }
                    } else { ready.append(matter) }
                    continue
                }
                try await forPerson.retireNotice(matter, because: isBehind ? .cancelled : .replaced)
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append(matter.id + ": " + error.localizedDescription) }
        }
        let together = toldTogether(ready)
        let groups = Array(visits.values) + [together]
        let rest = Set(groups.flatMap { $0.dropFirst().map(\.id) })
        for matter in ready + visits.values.compactMap(\.first) where !rest.contains(matter.id) {
            try Task.checkCancellation()
            do {
                let group = groups.first { $0.first?.id == matter.id } ?? []
                let result = try await deliver(matter.id, retrying: retrying, telling: Array(group.dropFirst()))
                if result.deliveryProjection == .accepted { released += 1 }
                for (door, outcome) in result.destinationOutcomes {
                    if case .notDelivered(let reason) = outcome { failures.append(matter.id + " " + door + ": " + reason) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append(matter.id + ": " + error.localizedDescription) }
        }
        if !failures.isEmpty {
            throw ToolFailureError("Delivery still owed (\(released) settled): " + failures.joined(separator: "; "),
                effects: .unknown, owner: "experiences", code: "held_delivery_unavailable",
                instruction: "Repair the named door. An unconfirmed send needs the door's own receipt before another attempt.", recovery: .reconcile)
        }
        return released
    }
}
