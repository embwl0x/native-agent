import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `DelegationOutcomeEventRunner.swift` | Reconcile delegations and signal due Codex pickup checks from events and deadlines. |

struct DelegationOutcomeEventRunner: EventDeadlineLoopRunner {
    let underlying: DelegationOutcomeLoop
    let work: DelegationBackgroundWork
    let port: any DelegationBackgroundWorkPort
    let dataRoot: URL
    let deferral: DelegationDeferralState
    let watchedPaths: [URL]

    var loopId: String { underlying.loopId }
    var wake: OrganWake { underlying.wake }
    func shutdown() async { await port.stopAgentConversations() }

    func tickOutcome() async -> LoopTickOutcome {
        do { try ProviderStreamGuardConfig.fromEnvironment().validate() }
        catch { return .failed(error: error.localizedDescription) }
        await AgentJobFlights.shared.checkPickups(in: dataRoot, now: Date())
        if await deferral.takeReplyReconciliation() {
            do { try await port.reconcileReplyDeliveries(dataRoot: dataRoot) }
            catch {
                await deferral.requestReplyReconciliation()
                if Task.isCancelled { return .skipped(reason: "Delegation reply handling cancelled", healthNeutral: true) }
                return .failed(error: "Reply reconciliation failed: \(error.localizedDescription)")
            }
        }
        do {
            let noticeCheck = Date()
            await deferral.beginStaleNoticeCheck(at: noticeCheck)
            let archived = try await work.reconcileStaleAdverseDelegationNotices(dataRoot: dataRoot, now: noticeCheck)
            if archived > 0 {
                FileHandle.standardError.write(Data(
                    "DelegationOutcomeLoop: archived \(archived) stale adverse delegation cards\n".utf8
                ))
            }
        } catch {
            FileHandle.standardError.write(Data(
                "DelegationOutcomeLoop: stale adverse notice reconciliation failed: \(error)\n".utf8
            ))
        }
        let outcome = await underlying.tickOutcome()
        var unreconciled: String?
        do { try await port.retryRequestedResults(dataRoot: dataRoot) }
        catch is CancellationError { return .skipped(reason: "Delegation reply handling cancelled", healthNeutral: true) }
        catch { unreconciled = "Requested result notifications could not be reconciled: \(error.localizedDescription)" }
        do {
            await deferral.beginDeskWaitCheck()
            try await port.reconcileAgentConversations()
        } catch is CancellationError {
            return .skipped(reason: "Delegation reply handling cancelled", healthNeutral: true)
        } catch {
            return .failed(error: "Saved agent conversations could not be reconciled: \(error.localizedDescription)")
        }
        if let unreconciled { return .failed(error: unreconciled) }
        return outcome
    }

    func physiologyEvents() -> AsyncStream<Void> {
        let deliveryPaths = watchedPaths.filter {
            $0.path.contains("codex-completion-lifecycle") || $0.path.contains("/slack/")
                || $0.path.contains("/telegram/") || $0.path.contains("/icloud/")
        }
        let ordinaryPaths = watchedPaths.filter { !deliveryPaths.contains($0) }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let journalChanges = StoreChangeBus.shared.changes()
            let routes = EventDeadlinePhysiology.storeAndFileEvents(
                paths: [dataRoot.appendingPathComponent("chat/sessions.json"), dataRoot.appendingPathComponent("user_prefs.json")],
                notifications: [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
                    DelegationOutcomeLoop.WorkRemaining.name])
            let deliveryEvents = EventDeadlinePhysiology.storeAndFileEvents(paths: deliveryPaths, loopId: nil)
            let ordinaryEvents = EventDeadlinePhysiology.storeAndFileEvents(
                paths: ordinaryPaths, notifications: [BotRunQueue.DidChange.name], loopId: nil)
            let networkChanges = NetworkSense.changes
            let task = Task {
                await withTaskGroup(of: String.self) { group in
                    group.addTask {
                        for await up in networkChanges {
                            guard !Task.isCancelled else { break }
                            if up { continuation.yield(()) }
                        }
                        return "network path"
                    }
                    group.addTask {
                        guard !Task.isCancelled else { return "reply-delivery journal" }
                        do { try await work.fileFailedIOSReplies(dataRoot: dataRoot, deferral: deferral) }
                        catch { nativeLog("Reply failure filing failed: %@", error.localizedDescription) }
                        for await change in journalChanges where change.store == .replyDelivery
                            && NativeAgentWorkspaceRoot.relativePath(
                                change.path.standardizedFileURL.path,
                                under: dataRoot.standardizedFileURL.path
                            ).map({ !$0.isEmpty }) == true {
                            guard !Task.isCancelled else { break }
                            do { try await work.fileFailedIOSReplies(dataRoot: dataRoot, deferral: deferral, changedPath: change.path) }
                            catch { nativeLog("Reply failure filing failed: %@", error.localizedDescription) }
                            guard !Task.isCancelled else { break }
                            await deferral.requestReplyReconciliation()
                            guard !Task.isCancelled else { break }
                            continuation.yield(())
                        }
                        return "reply-delivery journal"
                    }
                    group.addTask {
                        for await _ in deliveryEvents {
                            guard !Task.isCancelled else { break }
                            await deferral.requestReplyReconciliation()
                            guard !Task.isCancelled else { break }
                            continuation.yield(())
                        }
                        return "delivery files"
                    }
                    group.addTask {
                        for await _ in ordinaryEvents {
                            guard !Task.isCancelled else { break }
                            continuation.yield(())
                        }
                        return "delegation files"
                    }
                    group.addTask {
                        guard !Task.isCancelled else { return "reply routes" }
                        for await _ in routes {
                            guard !Task.isCancelled else { break }
                            await deferral.requestReplyReconciliation()
                            guard !Task.isCancelled else { break }
                            continuation.yield(())
                        }
                        return "reply routes"
                    }
                    if let source = await group.next(), !Task.isCancelled {
                        nativeLog("DelegationOutcomeLoop: %@ event source ended; rebuilding fan-in", source)
                        continuation.finish()
                    }
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func nextMeaningfulDeadline(after now: Date) async -> Date? {
        let pickup = await AgentJobFlights.shared.nextPickup(in: dataRoot).map { max($0, now.addingTimeInterval(0.001)) }
        var quietEnd: Date?
        do {
            if let window = try TurnQuietHoursWindow.checkedRead(dataRoot: dataRoot),
               window.contains(hour: Calendar.current.component(.hour, from: now)) {
                quietEnd = window.end(after: now)
                await deferral.requestReplyReconciliation()
            }
        } catch {
            await settle {
                await BackgroundLoopLifetimes.shared.recordOutOfBandOutcome(loopId: loopId,
                    outcome: .failed(error: """
                        Reply quiet-hours preferences unavailable: \(error.localizedDescription). Use quiet_hours.set or quiet_hours.clear to rearm release.
                        """))
            }
        }
        var earliestStaleNoticeExpiry: Date?
        do {
            let noticeCheckedAt = await deferral.staleNoticeCheckStartedAt ?? now
            earliestStaleNoticeExpiry = try await ForPerson.at(dataRoot).matters().compactMap { matter -> Date? in
                guard matter.face?.from == "delegation_outcome", !matter.id.contains("-rollup:"),
                      matter.face?.row?.tone == .failed || matter.owes["decide"] != nil,
                      ForPerson.reading(matter) == .unread || ForPerson.reading(matter) == .read,
                      let at = NativeTimestampFormat.parseISO8601FractionalFirst(matter.at) else { return nil }
                let expiry = at.addingTimeInterval(7 * 86_400)
                return expiry > noticeCheckedAt ? expiry : nil
            }.min().map { max($0, now.addingTimeInterval(0.001)) }
        } catch is CancellationError {
            return nil
        } catch {
            nativeLog("DelegationOutcomeLoop: stale adverse notice deadlines unavailable: %@", error.localizedDescription)
        }
        do {
            let items = try await DeskStore(dataRoot: dataRoot).liveState().items
            let byHandle = Dictionary(uniqueKeysWithValues: items.map { ($0.handle, $0) })
            let checkedAt = await deferral.deskWaitCheckStartedAt ?? now
            let next = items.lazy.filter {
                !$0.status.isTerminal && $0.continuation?.state == .ready && $0.continuation?.reason == DeskContinuation.parkedReason
            }.compactMap { item -> Date? in
                var seen: Set<String> = []
                var current: DeskItem? = item
                var latest = checkedAt
                while let row = current, seen.insert(row.handle).inserted {
                    if let until = row.deferUntil.flatMap(DeskSequencing.parseDeferStamp) { latest = max(latest, until) }
                    current = row.parent.flatMap { byHandle[$0] }
                }
                return latest > checkedAt ? latest : nil
            }.min()
            return [pickup, quietEnd, earliestStaleNoticeExpiry, next.map { max($0, now.addingTimeInterval(0.001)) }].compactMap { $0 }.min()
        } catch is CancellationError {
            return nil
        } catch {
            await BackgroundLoopLifetimes.shared.recordOutOfBandOutcome(loopId: loopId,
                outcome: .failed(error: "Desk continuation deadlines are unavailable: \(error.localizedDescription)"))
            return [pickup, quietEnd, earliestStaleNoticeExpiry].compactMap { $0 }.min()
        }
    }
}
