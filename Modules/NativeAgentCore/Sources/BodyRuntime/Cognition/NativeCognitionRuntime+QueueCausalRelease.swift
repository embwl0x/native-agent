import Foundation
import NativeAgentShared
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+QueueCausalRelease.swift` | Release exact causal and news waits with readiness checked against the current items |

extension NativeCognitionRuntime {
    enum CausalEdge: Sendable {
        case time
        case happening(Experience)
        case desk(changed: Set<String>)
    }

    func releaseCausalMoments(_ edge: CausalEdge, only declarations: Set<String>? = nil) async {
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        let revision = DeskStore.currentRevision
        let store = DeskStore(dataRoot: dataRoot)
        do {
            let items: [DeskItem]
            if pursuitReadRevision == revision {
                items = pursuitCandidates
            } else {
                items = try await store.liveState().items
            }
            let at = now()
            let candidates = items.compactMap(MyQueue.causalEntry).filter { entry in
                guard !MyQueue.isOver(entry, at: at) else { return false }
                guard let declarations else { return true }
                return entry.step.causalWait.map { declarations.contains(MyQueue.causalPrefix(entry.item.handle, $0)) } == true
            }
            guard !candidates.isEmpty else { return }
            let targets: [String: DeskItem]
            let archive: [String: ArchiveRecord]
            if case .desk(let changed) = edge {
                targets = Dictionary(items.filter { changed.contains($0.handle) }.map { ($0.handle, $0) },
                    uniquingKeysWith: { first, _ in first })
                if changed.contains(where: { targets[$0] == nil }) {
                    archive = Dictionary(try await store.archivedRecords().map { ($0.handle, $0) },
                        uniquingKeysWith: { _, last in last })
                } else { archive = [:] }
            } else {
                targets = [:]
                archive = [:]
            }
            lazy var plan = DeskSequencing.compute(items: items, now: at)
            var checked = false
            for entry in candidates {
                guard !isAdmissionClosed, !Task.isCancelled,
                      let wait = entry.step.causalWait, let filed = DeskClock.parseISO(wait.since) else { return }
                let cause: String, result: String
                var source: String?
                var sources = entry.step.peers + entry.step.elevated
                switch (wait.trigger, edge) {
                case (.at, .time):
                    guard let fired = try await MyQueue.firedTimeCause(entry, dataRoot: dataRoot) else { continue }
                    guard !isAdmissionClosed, !Task.isCancelled, revision == DeskStore.currentRevision else { return }
                    cause = fired
                    result = fired
                case let (.happening(kind, subject), .happening(experience)):
                    guard var happening = experience.happening, happening.kind == kind, happening.subject == subject,
                          !AgentConversationStore.carriesNoReply(happening), DeskClock.parseISO(experience.at).map({ $0 > filed }) == true else { continue }
                    cause = experience.id
                    source = experience.id
                    sources += (happening.peers ?? []) + (happening.elevated ?? []) + (experience.steeredBy ?? [])
                    happening.once = ""
                    happening.settled = nil
                    result = try JSONValue.fromEncodable(happening).serializedSHA256()
                case let (.desk(handle), .desk(changed)):
                    guard changed.contains(handle) else { continue }
                    if let target = targets[handle] {
                        cause = target.updatedAt
                        result = try MyQueue.deskResult(target)
                    } else if let target = archive[handle] {
                        cause = target.closedAt
                        result = MyQueue.deskTerminalResult(target.finalStatus.rawValue)
                    } else { continue }
                    guard DeskClock.parseISO(cause).map({ $0 > filed }) == true else { continue }
                default: continue
                }
                checked = true
                guard plan.byHandle[entry.item.handle]?.isReady == true else { continue }
                let root = dataRoot, item = entry.item
                let prefix = MyQueue.causalPrefix(item.handle, wait)
                let key = "queue:" + item.handle
                let line = MyQueueReady.line(item, at: at, dataRoot: root)
                let evidence = source.map { " Record: " + $0 + "." } ?? ""
                let moment = Happening(.moment, subject: key, door: key, who: "self", words: line.head,
                    once: prefix + SHA256Hex.of(utf8: cause), peers: Array(Set(sources)).sorted(),
                    shows: "What you waited for came: \(wait.trigger.words)." + evidence + " " + line.rest,
                    taskRange: line.taskRange, taskAccess: item.step?.fileAccessCeiling)
                await Attention.postCausalMoment(moment, prefix: prefix, result: result, baseline: wait.baseline,
                                                 source: source, dataRoot: root).value
            }
            if checked { mended(["causal"]) }
        } catch is CancellationError {
            return
        } catch {
            owe("causal", MyQueueReady.owner, "A declared cause could not be checked: " + error.localizedDescription, underlying: error)
        }
    }

    func offerPursuitReturn(_ decision: MyQueue.PursuitReturn, admission: MomentAdmission) async -> Bool {
        let store = ExperienceStore.at(dataRoot)
        let item = admission.moment.item
        let id = Happening.id(once: decision.once)
        do {
            if let existing = try await store.experience(id) {
                if existing.isOpen, await admits(admission) { open([existing]) }
                return true
            }
            var sources = decision.authority.peers + decision.authority.elevated
            if let closing = decision.closingSources {
                sources += closing
            } else {
                sources += try await store.deskClosingSources(handle: decision.lane.handle, operation: decision.opID,
                    since: DeskClock.parseISO(decision.lane.openedAt) ?? decision.occurrence)
            }
            guard await admits(admission) else { return true }
            let key = "queue:" + item.handle
            let moment = Happening(.moment, subject: key, door: key, who: "self",
                words: "The last step of your pursuit desk.\(item.alias) ended. desk.\(decision.lane.alias) is \(decision.lane.status.rawValue).",
                once: decision.once, peers: Array(Set(sources)).sorted(),
                shows: "Decide whether to continue with a new step (lane_of desk.\(item.alias)), name a wait, finish the pursuit, let it go or tell the user.")
            await Attention.postCausalMoment(moment, prefix: decision.prefix, result: decision.opID, baseline: nil,
                                             source: nil, dataRoot: dataRoot).value
            return try await store.experience(id) != nil
        } catch {
            owe("causal", MyQueueReady.owner, "The pursuit's last step could not be checked: " + error.localizedDescription, underlying: error)
            return false
        }
    }

    func releaseNewsIntentions(touchedBy line: String, watch: String) async {
        let store = DeskStore(dataRoot: dataRoot)
        let entries: [MyQueue.Entry]
        do {
            entries = MyQueue.entries(try await store.liveState()).filter {
                if case .news? = $0.item.nextMove.when { return $0.step.canRun && !MyQueue.isOver($0, at: now()) }
                return false
            }
        } catch {
            ModuleLog(category: "Cognition")("News intention release unavailable: %@", error.localizedDescription)
            return
        }
        let words = entries.compactMap { entry -> (id: String, words: String)? in
            guard case .news(let words)? = entry.item.nextMove.when else { return nil }
            return (entry.item.handle, words)
        }
        guard !words.isEmpty, let touched = await substrate.newsIntentionsTouched(by: line, among: words) else { return }
        var released = false
        for handle in touched {
            guard let weighed = entries.first(where: { $0.item.handle == handle }), !isAdmissionClosed, !Task.isCancelled else { continue }
            do {
                if try await MyQueue.releaseNews(weighed, summary: String(line.prefix(160)) + " (" + watch + ")", store: store, at: now()) {
                    released = true
                }
            } catch {
                ModuleLog(category: "Cognition")("News release for %@ unavailable: %@", handle, error.localizedDescription)
            }
        }
        if released { await startPursuitRefresh() }
    }
}
