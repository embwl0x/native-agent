import Foundation
import SenseCore
import PersistenceCore
import DeskCore
import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `DeskNotifyRunner.swift` | Desk matters and nags; ForPerson changes arm the quiet-window end deadline, which releases owed doors |

public final class DeskNotifyRunner: EventDeadlineLoopRunner {
    private let propose: @Sendable (JSONValue) async throws -> DeskNotificationProposal
    private let attention: AttentionRouter
    private let deskDeadline = Mutex<Date?>(nil)
    public init(dataRoot: URL,
                attention: AttentionRouter,
                propose: @escaping @Sendable (JSONValue) async throws -> DeskNotificationProposal) {
        self.propose = propose
        self.dataRoot = dataRoot
        self.attention = attention
    }

    public var wake: OrganWake { .onChange }
    let dataRoot: URL

    public var loopId: String { "desk_notify" }

    public func physiologyEvents() -> AsyncStream<Void> {
        let store = DeskStore(dataRoot: dataRoot)
        let events = EventDeadlinePhysiology.storeAndFileEvents(
            paths: [store.opsPath, store.basePath, DeskNagConfigStore(dataRoot: dataRoot).configPath,
                    dataRoot.appendingPathComponent("abilities/desk-notify.js"),
                    dataRoot.appendingPathComponent("user_prefs.json")],
            notifications: [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
        )
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let files = Task {
            for await _ in events { pair.continuation.yield(()) }
        }
        let matters = Task {
            for await _ in await ForPerson.at(dataRoot).changes() { pair.continuation.yield(()) }
        }
        pair.continuation.onTermination = { _ in files.cancel(); matters.cancel() }
        return pair.stream
    }

    public func nextMeaningfulDeadline(after now: Date) async -> Date? {
        let held: Bool
        do { held = try await AttentionRouter.hasHeld(dataRoot: dataRoot) }
        catch is CancellationError { return nil }
        catch {
            await recordDeadlineFailure(error, source: "held notification record")
            return nil
        }
        let quietEnd: Date?
        do {
            quietEnd = try AttentionRouter.quietHoursEnd(at: now, dataRoot: dataRoot)
        } catch {
            await recordDeadlineFailure(error, source: "quiet-hours preferences")
            return nil
        }
        let next = deskDeadline.withLock { $0 }
        return [next, held ? quietEnd : nil].compactMap { $0 }.min()
    }

    private func recordDeadlineFailure(_ error: any Error, source: String) async {
        await settle {
            await BackgroundLoopLifetimes.shared.recordOutOfBandOutcome(loopId: self.loopId,
                outcome: .failed(error: "Desk notification \(source) unavailable: \(error.localizedDescription). Repair the source to rearm delivery."))
        }
    }

    public func tickOutcome() async -> LoopTickOutcome {
        deskDeadline.withLock { $0 = nil }
        let outcome = await notify()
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

    private func notify() async -> LoopTickOutcome {
        let store = DeskStore(dataRoot: dataRoot)
        var released = 0
        var failures: [String] = []
        if !Task.isCancelled {
            do { released = try await AttentionRouter.release(dataRoot: dataRoot, router: attention) }
            catch is CancellationError { return cancelledOutcome(failures: failures) }
            catch { failures.append("Held notification release: \(error.localizedDescription)") }
        }
        let prepared: Result<(DeskNotificationRead, DeskNotificationProposal), Error>
        do {
            try Task.checkCancellation()
            let read = try await DeskNotificationRead.read(dataRoot: dataRoot, now: Date())
            let proposal = try await propose(read.input)
            _ = try await read.commit(proposal, dataRoot: dataRoot)
            try Task.checkCancellation()
            deskDeadline.withLock { $0 = proposal.deadline.map { Date(timeIntervalSince1970: $0) } }
            prepared = .success((read, proposal))
        } catch {
            prepared = .failure(error)
        }
        let read: DeskNotificationRead
        let proposal: DeskNotificationProposal
        switch prepared {
        case .success(let value): (read, proposal) = value
        case .failure(let error):
            if error is CancellationError || (error as? PartCallError)?.code == "cancelled" {
                return cancelledOutcome(failures: failures)
            }
            if error is DeskNotificationRead.ChangedRead, released == 0, failures.isEmpty { return .skipped(reason: "the Desk changed during this pass") }
            return .failed(error: "Desk notification proposal/commit: \(error)"
                + (released > 0 ? "; released \(released) held notification(s)" : "")
                + (failures.isEmpty ? "" : "; " + failures.joined(separator: "; ")))
        }
        let state = read.state
        let decisions = proposal.notifications
        var notified = 0
        var deferred = Set<String>()
        let nagCount: Int
        do { nagCount = try await publishNags(proposal, read: read, failures: &failures, deferred: &deferred) }
        catch { return cancelledOutcome(failures: failures) }
        if Task.isCancelled { return cancelledOutcome(failures: failures) }
        if decisions.isEmpty && nagCount == 0 && released == 0 && failures.isEmpty {
            return .notNeeded("no Desk notification due")
        }
        for decision in decisions {
            guard !Task.isCancelled else { break }
            guard let item = state.items.first(where: { $0.handle == decision.handle }) else {
                failures.append("\(decision.handle) notification has no observed Desk item")
                continue
            }
            let revision = item.status.isTerminal
                ? (item.closedAt ?? decision.observedUpdatedAt)
                : decision.observedUpdatedAt
            var outcome: AttentionOutcome?
            if !Task.isCancelled {
                do {
                    let prefix = "desk_notify:\(decision.handle):"
                    let id: String
                    if decision.oneTimeAnnouncement {
                        let explicitID = prefix + "explicit"
                        let saved = try await ForPerson.at(dataRoot).matters()
                        id = saved.first { $0.id == explicitID }?.id ?? saved.last { $0.id.hasPrefix(prefix) }?.id ?? explicitID
                    } else {
                        id = prefix + revision
                    }
                    outcome = try await attention.tell(Matter(id: id,
                        form: decision.level == "urgent" ? .wentWrong : item.status.isTerminal ? .done : .words,
                        from: "desk", title: decision.title, summary: decision.body,
                        open: "page:desk/" + decision.handle, evidence: [.init(source: "desk", id: decision.handle)]),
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
            guard outcome?.deliveryProjection == .accepted else { continue }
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
            + (nagCount > 0 ? " + \(nagCount) recorded nag(s)" : "") + held)
    }

    private func publishNags(_ proposal: DeskNotificationProposal, read: DeskNotificationRead,
                             failures: inout [String], deferred: inout Set<String>) async throws -> Int {
        try Task.checkCancellation()
        if proposal.openWindow {
            if !proposal.digest.isEmpty {
                if try await deliverNag(title: proposal.digestTitle, body: proposal.digestBody,
                    label: "unmute digest:\(read.config.windowId)", failures: &failures, deferred: &deferred)?.deliveryProjection == .accepted {
                    let error: String? = await settle {
                        do {
                            _ = try await read.commit(proposal, dataRoot: self.dataRoot, digestAccepted: true)
                            return nil
                        } catch { return "unmute digest stamp: \(error)" }
                    }
                    if let error { failures.append(error) }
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
               outcome.deliveryProjection == .accepted || outcome.deliveryProjection == .deferred {
                delivered += 1
                let error: String? = await settle {
                    do { try await read.recordNagDelivery(nag, dataRoot: self.dataRoot); return nil }
                    catch { return "\(nag.handle) nag stamp: \(error)" }
                }
                if let error { failures.append(error) }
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
