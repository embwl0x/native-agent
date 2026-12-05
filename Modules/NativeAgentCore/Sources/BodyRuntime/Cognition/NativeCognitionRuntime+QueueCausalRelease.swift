import Foundation
import NativeAgentShared
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+QueueCausalRelease.swift` | Release exact causal and news waits |

extension NativeCognitionRuntime {
    enum CausalEdge: Sendable {
        case time(handle: String, since: String, occurrence: Date)
        case happening(Experience)
        case desk(changed: Set<String>)
    }

    func releaseCausalMoments(_ edge: CausalEdge) async {
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        let revision = SwiftNativeDeskStore.currentRevision
        let store = SwiftNativeDeskStore(dataRoot: dataRoot)
        do {
            let items: [DeskItem]
            if pursuitReadRevision == revision {
                items = pursuitCandidates
            } else {
                items = try await store.liveState().items
            }
            let at = now()
            let candidates = items.compactMap(MyQueue.causalEntry).filter { !MyQueue.isOver($0, at: at) }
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
            var plan: DeskSequencing.Plan?
            var checked = false
            for entry in candidates {
                guard !isAdmissionClosed, !Task.isCancelled,
                      let wait = entry.step.causalWait, let filed = DeskClock.parseISO(wait.since) else { return }
                let cause: String, result: String
                var source: String?
                var sources = entry.step.peers + entry.step.elevated
                switch (wait.trigger, edge) {
                case let (.at(date), .time(handle, since, occurrence))
                    where handle == entry.item.handle && since == wait.since && date == occurrence && at >= date:
                    cause = since
                    result = since
                case let (.happening(kind, subject), .happening(experience)):
                    guard var happening = experience.happening, happening.kind == kind, happening.subject == subject,
                          DeskClock.parseISO(experience.at).map({ $0 > filed }) == true else { continue }
                    cause = experience.id
                    source = experience.id
                    sources += (happening.peers ?? []) + (happening.elevated ?? []) + (experience.steeredBy ?? [])
                    happening.once = ""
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
                if plan == nil { plan = DeskSequencing.compute(DeskState(items: items, generatedTs: ""), now: at) }
                guard plan?.byHandle[entry.item.handle]?.isReady == true else { continue }
                let root = dataRoot, item = entry.item
                let prefix = MyQueue.causalPrefix(item.handle, wait)
                let key = "queue:" + item.handle
                let line = MyQueueReady.line(item, at: at, dataRoot: root)
                let evidence = source.map { " Record: " + $0 + "." } ?? ""
                let moment = Happening(.moment, subject: key, door: key, who: "self", words: line.head,
                    once: prefix + SHA256Hex.of(utf8: cause), peers: Array(Set(sources)).sorted(),
                    shows: "What you waited for came: \(wait.trigger.words)." + evidence + " " + line.rest)
                await Attention.postCausalMoment(moment, prefix: prefix, result: result, baseline: wait.baseline,
                                                 source: source, dataRoot: root).value
            }
            if checked { mended(["causal"]) }
        } catch is CancellationError {
            return
        } catch {
            owe("causal", MyQueueReady.owner, "A declared cause could not be checked: " + error.localizedDescription)
        }
    }

    func releaseNewsIntentions(touchedBy line: String, watch: String) async {
        let store = SwiftNativeDeskStore(dataRoot: dataRoot)
        let entries: [MyQueue.Entry]
        do {
            entries = MyQueue.entries(try await store.liveState()).filter {
                if case .news? = MyQueue.when($0) { return $0.step.status != "stopped" && !MyQueue.isOver($0, at: now()) }
                return false
            }
        } catch {
            ModuleLog(category: "Cognition")("News intention release unavailable: %@", error.localizedDescription)
            return
        }
        let words = entries.compactMap { entry -> (id: String, words: String)? in
            guard case .news(let words)? = MyQueue.when(entry) else { return nil }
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
