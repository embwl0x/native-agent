import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindStream+Work.swift` | What woke a piece of work, checked against its Desk item before its conversation opens on it |

extension MindStream {
    struct WorkAtHand: Sendable {
        let item: DeskItem
        let answer: (session: String, route: TurnEnvelope)?
        var step: DeskStep? { item.step }
        var occurrence: Bool { !item.takesRounds && step?.standingOccurrence == true }
    }

    private static var seats: Int {
        let process = ProcessInfo.processInfo
        switch process.thermalState {
        case .nominal: return process.isLowPowerModeEnabled ? 2 : max(2, process.activeProcessorCount / 2)
        case .fair: return 2
        case .serious, .critical: return 1
        @unknown default: return 2
        }
    }

    func takeSeat() async -> Bool {
        guard seated >= Self.seats else { seated += 1; return true }
        let waiter = ScopedWaiter()
        waitingForSeat.append(waiter)
        await waiter.park()
        let given = !waitingForSeat.contains { $0 === waiter }
        waitingForSeat.removeAll { $0 === waiter }
        guard given, !closed, !Task.isCancelled else {
            if given { leaveSeat() }
            return false
        }
        return true
    }

    func leaveSeat() {
        seated -= 1
        while seated < Self.seats, !waitingForSeat.isEmpty {
            seated += 1
            waitingForSeat.removeFirst().resume()
        }
    }

    func workAtHand(on session: String) async throws -> WorkAtHand? {
        guard let handle = WorkConversation.handle(session),
              let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first(where: { $0.handle == handle }) else { return nil }
        try await WorkConversation.open(item, dataRoot: dataRoot)
        return WorkAtHand(item: item, answer: WorkConversation.answerRoute(item, at: Date(), dataRoot: dataRoot))
    }

    static func wake(_ happenings: [Happening], records: [Experience], of work: WorkAtHand) -> WorkConversation.Wake {
        let answered = work.step?.causalWait.flatMap { wait in
            let prefix = MyQueue.causalPrefix(work.item.handle, wait)
            return happenings.first { $0.kind == .moment && $0.once.hasPrefix(prefix) }
        }
        let moment = answered ?? happenings.first { MyQueue.isCausalMoment($0) } ?? happenings.first { $0.kind == .moment }
        var trigger = answered == nil ? nil : work.step?.causalWait?.trigger
        if case .first(let choices)? = trigger, let moment,
           let record = records.first(where: { $0.happening?.once == moment.once }) {
            let key = record.evidence.first { $0.source == "causal-result" }?.id
            if let key, key.hasPrefix("first:"), let index = Int(key.dropFirst(6)), choices.indices.contains(index) {
                trigger = choices[index]
            } else if key == "row" {
                trigger = choices.first { ($0.time == nil) == record.cause.contains(where: { $0 != moment.cause }) }
            }
        }
        let words = [work.step?.words.trimmedNonEmpty ?? work.item.plainTitle, trigger?.words]
        let repeated = work.step?.rhythm != nil && work.step?.action == nil && work.step?.say == nil
            && work.item.round?.quietTurn != nil && work.item.handledThrough.map { $0 >= work.item.updatedAt } == true
            && !happenings.isEmpty && happenings.allSatisfy {
                $0.kind == .moment && $0.subject == "queue:" + work.item.handle && !MyQueue.isCausalMoment($0) && $0.matures == nil
            }
        return WorkConversation.Wake(item: work.item, kind: moment?.kind ?? .returned, trigger: trigger,
            pursuitReturn: moment.flatMap { MyQueue.isPursuitReturn($0) ? $0 : nil },
            repeatingRead: repeated, subject: words.compactMap { $0 }.joined(separator: "\n"))
    }

    static func independentlyRequested(_ rows: [Experience], in item: DeskItem?) -> Bool {
        item?.isOwnWork == true && rows.allSatisfy { $0.happening?.ownWork == false }
    }

    func currentQueueMoments(_ happenings: [Experience], on route: String, inBatch: Bool = false) async -> [Experience] {
        func handle(_ experience: Experience) -> String? {
            guard let happening = experience.happening, happening.kind == .moment, happening.subject.hasPrefix("queue:") else { return nil }
            return String(happening.subject.dropFirst("queue:".count))
        }
        let moments = happenings.compactMap { experience in handle(experience).map { (experience: experience, handle: $0) } }
        let work = WorkConversation.handle(route)
        guard !happenings.isEmpty, work != nil || !moments.isEmpty else { return happenings }
        func unavailable(_ experience: Experience, _ error: any Error) {
            guard !inBatch else { return }
            nativeLog("MindStream: %@ waits for the Desk to be read: %@", experience.id, error.localizedDescription)
        }
        let store = DeskStore(dataRoot: dataRoot)
        let revision = DeskStore.currentRevision
        let items: [DeskItem]
        do { items = try await store.liveState().items }
        catch is CancellationError { return work == nil ? happenings.filter { handle($0) == nil } : [] }
        catch {
            for moment in moments { unavailable(moment.experience, error) }
            return work == nil ? happenings.filter { handle($0) == nil } : []
        }
        func refiled(_ item: DeskItem, after moment: Experience) -> Bool {
            guard let filed = item.step?.filedAt.flatMap(DeskClock.parseISO), let born = DeskClock.parseISO(moment.at) else { return false }
            return filed > born
        }
        func stopped(_ item: DeskItem, after moment: Experience) -> Bool {
            guard item.takesRounds, let round = item.round, round.outcome == .stopped, let end = DeskClock.parseISO(round.at),
                  let born = DeskClock.parseISO(moment.at) else { return false }
            return end > born
        }
        let own = work.flatMap { key in items.first { $0.handle == key && $0.isOwnWork } }
        if own != nil {
            let asked = happenings.filter { $0.happening?.ownWork == false }
            if asked.contains(where: { !Self.receiptOnly($0) }) { return asked }
        }
        var current: [Experience] = []
        func isUnattended(_ experience: Experience, _ item: DeskItem?) -> Bool {
            if let item, item.takesRounds, !item.isOwnWork, item.step?.owedToPerson == true { return false }
            return MyQueue.isCausalMoment(experience.happening) || item.map { $0.isOwnWork || $0.goesOn } == true
        }
        let unattended = own != nil || moments.contains { moment in isUnattended(moment.experience, items.first { $0.handle == moment.handle }) }
        let refusal = unattended ? await UnattendedWork.checkedRefusal(dataRoot: dataRoot) : nil
        let now = Date()
        let index = MyQueueReady.Index(items, now: now)
        var ending: [(moment: Experience, reason: ObligationPhase.LetGo)] = []
        for experience in happenings {
            guard let key = handle(experience) else { current.append(experience); continue }
            if let item = index.items[key] {
                if inBatch, item.status.isTerminal { continue }
                if item.status == .done {
                    do { try await Attention.accept([experience], by: .init(source: "desk", id: key), dataRoot: dataRoot) }
                    catch { unavailable(experience, error); continue }
                } else if item.status == .canceled {
                    ending.append((experience, .cancelled))
                } else if item.step?.statusIsUnreadable == true {
                    continue
                } else if stopped(item, after: experience) {
                    ending.append((experience, .cancelled))
                } else if item.waitsForChange, !MyQueue.isCausalMoment(experience.happening),
                          let handled = item.handledThrough.flatMap(DeskClock.parseISO),
                          let once = experience.happening?.once, let offered = MyQueueCarried.occurrenceDate(once), offered <= handled {
                    ending.append((experience, .expired))
                } else if Self.isHour([experience]) {
                    do {
                        if try await Self.hourStillOffered(experience, dataRoot: dataRoot), !item.waitsOnParty, !refiled(item, after: experience),
                           item.step?.canRun != false, index.isReady(item) || MyQueueReady.held(item, at: now) {
                            current.append(experience)
                        } else { ending.append((experience, .expired)) }
                    } catch { unavailable(experience, error) }
                } else if item.isOwnWork, OwnWork.current == .off {
                    continue
                } else if let refusal, isUnattended(experience, item) {
                    if !item.isOwnWork, !refusal.keepCausalOffer { ending.append((experience, .abandoned)) }
                    continue
                } else if MyQueue.isCausalMoment(experience.happening) {
                    if let happening = experience.happening, MyQueue.causalStep(item, in: items, for: happening, at: now) != nil {
                        guard index.plan.byHandle[key]?.isReady == true else { continue }
                        if MyQueue.isRoomLoss(happening) {
                            guard let stands = await QueueSourceTime.lossStands(item, items: items, root: dataRoot),
                                  revision == DeskStore.currentRevision else { continue }
                            guard stands else { ending.append((experience, .expired)); continue }
                        }
                        current.append(experience)
                    } else { ending.append((experience, .abandoned)) }
                } else if item.waitsOnParty || item.step?.causalWait != nil || refiled(item, after: experience) {
                    ending.append((experience, .abandoned))
                } else if item.step?.canRun == false || !index.isReady(item) && !MyQueueReady.held(item, at: now) {
                    continue
                } else { current.append(experience) }
            } else if !inBatch {
                do {
                    guard let archived = try await store.archivedRecord(key) else {
                        try await tell([experience], Misplaced(why: "The piece of work this moment was for is no longer on the Desk."))
                        try await Attention.accept([experience], by: Self.readIn(Attention.stream), dataRoot: dataRoot)
                        continue
                    }
                    if archived.finalStatus == .done {
                        try await Attention.accept([experience], by: .init(source: "desk", id: key), dataRoot: dataRoot)
                    } else {
                        await Attention.letGo([experience], reason: archived.finalStatus == .canceled ? .cancelled : .expired, dataRoot: dataRoot)
                    }
                } catch is CancellationError { continue }
                catch { unavailable(experience, error) }
            }
        }
        if !inBatch, !ending.isEmpty {
            for end in ending { await Attention.letGo([end.moment], reason: end.reason, dataRoot: dataRoot) }
            await cognition?.startPursuitRefresh()
        }
        if let own, !own.status.isTerminal {
            guard refusal == nil else { return [] }
            if OwnWork.current != .whenever {
                guard OwnWork.current != .off, Self.isHour(current) else { return [] }
            }
            if let held = current.first(where: { $0.happening.flatMap(MyQueueReady.heldOccurrence) != nil }) {
                if !inBatch {
                    let hour = current.first { Self.isHour([$0]) }
                    await cognition?.takeHeld(held, hour: hour, item: own, index: index, revision: revision)
                }
                return []
            }
            if own.step?.causalWait != nil, Self.isHour(current), !current.contains(where: { MyQueue.isCausalMoment($0.happening) }) { return [] }
        }
        return current
    }
}
