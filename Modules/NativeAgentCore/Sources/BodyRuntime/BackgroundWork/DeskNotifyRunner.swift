import Foundation
import SenseCore
import PersistenceCore
import DeskCore
import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `DeskNotifyRunner.swift` | Arm Desk and live matter changes before startup reconciliation; release owed doors at quiet-window end and settle Desk notices and nags |

public final class DeskNotifyRunner: EventDeadlineLoopRunner {
    private let propose: @Sendable (DeskNotificationRead) async throws -> DeskNotificationProposal?
    private let attention: AttentionRouter
    private struct Schedule {
        enum Wake { case policy, delivery }
        var pending: Wake? = .policy
        var policyDeadline: Date?
        var deliveryDeadline: Date?

        mutating func takeDeliveryOnly(at now: Date) -> Bool {
            let delivery = pending == .delivery || deliveryDeadline.map { $0 <= now } == true
            let policyDue = policyDeadline.map { $0 <= now } == true
            let deliveryOnly = delivery && pending != .policy && !policyDue
            pending = nil
            deliveryDeadline = nil
            if policyDue { policyDeadline = nil }
            return deliveryOnly
        }
    }

    private let schedule = Mutex(Schedule())
    public init(dataRoot: URL,
                attention: AttentionRouter,
                propose: @escaping @Sendable (DeskNotificationRead) async throws -> DeskNotificationProposal?) {
        self.propose = propose
        self.dataRoot = dataRoot
        self.attention = attention
    }

    public var wake: OrganWake { .onChange }
    let dataRoot: URL

    public var loopId: String { "desk_notify" }

    public func physiologyEvents() -> AsyncStream<Void> {
        schedule.withLock { $0.pending = .policy }
        let store = DeskStore(dataRoot: dataRoot)
        let events = EventDeadlinePhysiology.storeAndFileEvents(
            paths: [store.opsPath, store.basePath, DeskNagConfigStore(dataRoot: dataRoot).configPath,
                    dataRoot.appendingPathComponent("abilities/desk-notify.js"),
                    dataRoot.appendingPathComponent("user_prefs.json")],
            notifications: [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
        )
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let files = Task { [continuation = pair.continuation] in
            for await _ in events {
                self.schedule.withLock { $0.pending = .policy }
                continuation.yield(())
            }
        }
        let matters = NotificationCenter.default.addObserver(of: ForPerson.at(dataRoot), for: ForPerson.DidChange.self) { [continuation = pair.continuation] change in
            guard !change.initial else { return }
            self.schedule.withLock { if $0.pending == nil { $0.pending = .delivery } }
            continuation.yield(())
        }
        pair.continuation.onTermination = { _ in files.cancel(); NotificationCenter.default.removeObserver(matters) }
        return pair.stream
    }

    public func nextMeaningfulDeadline(after now: Date) async -> Date? {
        let held: Bool
        do { held = try await AttentionRouter.hasHeld(dataRoot: dataRoot) }
        catch is CancellationError { return nil }
        catch {
            await recordDeadlineFailure(error, source: "held notification record")
            return schedule.withLock { $0.policyDeadline }
        }
        let quietEnd: Date?
        do {
            quietEnd = try AttentionRouter.quietHoursEnd(at: now, dataRoot: dataRoot)
        } catch {
            await recordDeadlineFailure(error, source: "quiet-hours preferences")
            return schedule.withLock { $0.policyDeadline }
        }
        return schedule.withLock {
            $0.deliveryDeadline = held ? quietEnd : nil
            return [$0.policyDeadline, $0.deliveryDeadline].compactMap { $0 }.min()
        }
    }

    private func recordDeadlineFailure(_ error: any Error, source: String) async {
        await settle {
            await BackgroundLoopLifetimes.shared.recordOutOfBandOutcome(loopId: self.loopId,
                outcome: .failed(error: "Desk notification \(source) unavailable: \(error.localizedDescription). Repair the source to rearm delivery."))
        }
    }

    public func tickOutcome() async -> LoopTickOutcome {
        let deliveryOnly = schedule.withLock { $0.takeDeliveryOnly(at: Date()) }
        let outcome = await notify(deliveryOnly: deliveryOnly)
        if !deliveryOnly {
            switch outcome {
            case .completed, .skipped(_, _, .notNeeded): break
            default: schedule.withLock { $0.pending = .policy }
            }
        }
        if Task.isCancelled || outcome == .skipped(reason: "cancelled", healthNeutral: true) {
            OrganJudge.beat(loopId, .stopped, note: "cancelled", cadence: wake.period)
        } else {
            OrganJudge.beat(loopId, tick: outcome, cadence: wake.period)
        }
        return outcome
    }

    private func cancelledOutcome(failures: [String]) -> LoopTickOutcome {
        failures.isEmpty ? .skipped(reason: "cancelled", healthNeutral: true)
            : .failed(error: "Desk notification partial failure: " + failures.prefix(5).joined(separator: "; "))
    }

    private func notify(deliveryOnly: Bool) async -> LoopTickOutcome {
        var released = 0
        var failures: [String] = []
        if !Task.isCancelled {
            do { released = try await attention.release() }
            catch is CancellationError { return cancelledOutcome(failures: failures) }
            catch { failures.append("Held notification release: \(error.localizedDescription)") }
        }
        func deliveryOutcome(_ released: Int, _ failures: [String]) -> LoopTickOutcome {
            if Task.isCancelled { return cancelledOutcome(failures: failures) }
            if !failures.isEmpty { return .failed(error: failures.joined(separator: "; ")) }
            return released == 0 ? .notNeeded("no notification due") : .completed(result: "released \(released) held notification(s)")
        }
        if deliveryOnly { return deliveryOutcome(released, failures) }
        let store = DeskStore(dataRoot: dataRoot)
        let read: DeskNotificationRead
        let proposal: DeskNotificationProposal
        var deferred = Set<String>()
        let nagCount: Int
        do {
            while true {
                try Task.checkCancellation()
                let current = try await DeskNotificationRead.read(dataRoot: dataRoot, now: Date())
                guard let decision = try await propose(current) else {
                    schedule.withLock { $0.policyDeadline = nil }
                    return deliveryOutcome(released, failures)
                }
                let recorded: Int
                do {
                    _ = try await current.commit(decision, dataRoot: dataRoot)
                    recorded = try await publishNags(decision, read: current, failures: &failures, deferred: &deferred)
                } catch is DeskNotificationRead.ChangedRead { continue }
                nagCount = recorded
                read = current
                proposal = decision
                break
            }
            try Task.checkCancellation()
            schedule.withLock { $0.policyDeadline = proposal.deadline.map { Date(timeIntervalSince1970: $0) } }
        } catch {
            if error is CancellationError || (error as? PartCallError)?.code == "cancelled" {
                return cancelledOutcome(failures: failures)
            }
            return .failed(error: "Desk notification proposal/commit: \(error)"
                + (released > 0 ? "; released \(released) held notification(s)" : "")
                + (failures.isEmpty ? "" : "; " + failures.joined(separator: "; ")))
        }
        let decisions = proposal.notifications
        var notified = 0
        if proposal.openWindow ? !proposal.digest.isEmpty && nagCount == 0 : nagCount < proposal.nags.count {
            schedule.withLock { $0.pending = .policy }
        }
        if Task.isCancelled { return cancelledOutcome(failures: failures) }
        if decisions.isEmpty && nagCount == 0 && released == 0 && failures.isEmpty {
            return .notNeeded("no Desk notification due")
        }
        for decision in decisions {
            guard !Task.isCancelled else { break }
            guard let item = read.item(decision.handle) else {
                failures.append("\(decision.handle) notification has no observed Desk item")
                continue
            }
            let revision = item.status.isTerminal
                ? (item.closedAt ?? decision.observedUpdatedAt)
                : decision.observedUpdatedAt
            var outcome: AttentionOutcome?
            if !Task.isCancelled {
                do {
                    let prefix = item.noticePrefix
                    let id: String
                    if decision.oneTimeAnnouncement {
                        let explicitID = prefix + "explicit"
                        let saved = try await ForPerson.at(dataRoot).matters()
                        id = saved.first { $0.id == explicitID }?.id ?? saved.last { $0.id.hasPrefix(prefix) && $0.face?.from == "desk" && $0.face?.row?.tone != .done }?.id ?? explicitID
                    } else {
                        id = prefix + revision
                    }
                    outcome = try await attention.tell(Matter(id: id,
                        form: decision.level == "urgent" ? .wentWrong : item.status.isTerminal ? .done : .words,
                        from: "desk", title: decision.title, summary: decision.body,
                        open: "page:desk/" + decision.handle, evidence: [.init(source: "desk", id: decision.handle)],
                        requested: read.notificationConsent(item)?.requested ?? decision.oneTimeAnnouncement),
                        reach: .person(from: nil), turn: nil, retrying: false)
                } catch is CancellationError { return cancelledOutcome(failures: failures) }
                catch { failures.append("\(decision.handle) notification route: \(error.localizedDescription)") }
            }
            if let outcome {
                for (destination, verdict) in outcome.destinationOutcomes {
                    if case .notDelivered(let reason) = verdict {
                        failures.append("\(decision.handle) \(destination): \(reason)")
                    }
                }
            }
            if let message = outcome?.deferredFields?["message"]?.stringValue { deferred.insert(message) }
            if outcome?.destinationOutcomes.values.contains(.delivered) == true { notified += 1 }
            guard outcome?.deliveryProjection == .accepted || outcome?.filedQuietly == true || outcome?.alreadyKnown == true else {
                schedule.withLock { $0.pending = .policy }
                continue
            }
            let stampError: String? = await settle {
                do {
                    if decision.oneTimeAnnouncement {
                        _ = try await store.markNotified(decision.handle)
                    } else {
                        _ = try await store.markNotifiedIfUnchanged(decision.handle, expectedUpdatedAt: decision.observedUpdatedAt)
                    }
                    return nil
                } catch { return "\(decision.handle) notification stamp: \(error)" }
            }
            if let stampError {
                nativeLog("desk_notify: %@ — may re-ping next tick", stampError)
                failures.append(stampError)
            }
        }
        let held = deferred.isEmpty ? "" : "; " + deferred.sorted().joined(separator: "; ")
        if !failures.isEmpty {
            return .failed(error: "Desk notification partial failure: "
                + failures.prefix(5).joined(separator: "; ") + held)
        }
        if Task.isCancelled { return cancelledOutcome(failures: failures) }
        return .completed(result: "notified \(notified) of \(decisions.count) Desk decision(s)"
            + (nagCount > 0 ? " + \(nagCount) recorded nag(s)" : "")
            + (released > 0 ? " + released \(released) held notification(s)" : "") + held)
    }

    private func publishNags(_ proposal: DeskNotificationProposal, read: DeskNotificationRead,
                             failures: inout [String], deferred: inout Set<String>) async throws -> Int {
        try Task.checkCancellation()
        if proposal.openWindow {
            if !proposal.digest.isEmpty {
                let digest = try await deliverNag(title: proposal.digestTitle, body: proposal.digestBody,
                    label: "unmute digest:\(read.config.windowId)", failures: &failures, deferred: &deferred)
                if digest?.deliveryProjection == .accepted || digest?.filedQuietly == true || digest?.alreadyKnown == true {
                    do {
                        _ = try await settle { try await read.commit(proposal, dataRoot: self.dataRoot, digestAccepted: true) }
                    } catch let changed as DeskNotificationRead.ChangedRead { throw changed }
                    catch { failures.append("unmute digest stamp: \(error)") }
                    return 1
                }
            }
            return 0
        }
        var delivered = 0
        for nag in proposal.nags {
            try Task.checkCancellation()
            if let outcome = try await deliverNag(title: nag.title, body: nag.body, label: "\(nag.handle):\(read.config.windowId)",
                deskHandle: nag.handle, failures: &failures, deferred: &deferred),
               outcome.deliveryProjection == .accepted || outcome.deliveryProjection == .deferred || outcome.filedQuietly || outcome.alreadyKnown {
                delivered += 1
                do { try await settle { try await read.recordNagDelivery(nag, dataRoot: self.dataRoot) } }
                catch let changed as DeskNotificationRead.ChangedRead { throw changed }
                catch { failures.append("\(nag.handle) nag stamp: \(error)") }
            }
        }
        return delivered
    }

    private func deliverNag(
        title: String,
        body: String,
        label: String,
        deskHandle: String? = nil,
        failures: inout [String],
        deferred: inout Set<String>
    ) async throws -> AttentionOutcome? {
        try Task.checkCancellation()
        let outcome: AttentionOutcome?
        do {
            outcome = try await attention.tell(Matter(id: "desk_nag:\(label)", form: .words, from: "desk",
                title: title, summary: body, open: deskHandle.map { "page:desk/" + $0 } ?? "page:desk",
                evidence: deskHandle.map { [.init(source: "desk", id: $0)] } ?? []),
                reach: .person(from: nil), turn: nil, retrying: false)
        } catch is CancellationError { throw CancellationError() }
        catch {
            outcome = nil
            failures.append("\(label) nag route: \(error.localizedDescription)")
        }
        if let outcome {
            for (destination, verdict) in outcome.destinationOutcomes {
                if case .notDelivered(let reason) = verdict { failures.append("\(label) nag \(destination): \(reason)") }
            }
        }
        if let message = outcome?.deferredFields?["message"]?.stringValue { deferred.insert(message) }
        return outcome
    }
}
