import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `OwedReturns.swift` | Bring every return the saved jobs still owe, say what each waits on, and scan them again whenever the store or the conversation index one waited on changes. |

actor OwedReturns {
    static let shared = OwedReturns()
    private var watches: [URL: Task<Void, Never>] = [:]
    private var reasons: [URL: [String: String]] = [:]

    func waiting(_ root: URL) -> [String: String] { reasons[root.standardizedFileURL] ?? [:] }

    func hold(_ job: String, dataRoot: URL, why: String) async {
        let root = dataRoot.standardizedFileURL
        give(why, to: job, root)
        guard watches[root] == nil else { return }
        let chat = root.appendingPathComponent("chat", isDirectory: true)
        let files = EventDeadlinePhysiology.storeAndFileEvents(paths: [
            chat.appendingPathComponent("sessions.json"), chat.appendingPathComponent("archive/sessions.jsonl")])
        let (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wake.yield()
        watches[root] = Task {
            let store = Task { for await _ in await ExperienceStore.at(root).changes(emitInitial: false) { wake.yield() } }
            let index = Task { for await _ in files { wake.yield() } }
            for await _ in wakes {
                if await self.bring(root) { break }
            }
            store.cancel()
            index.cancel()
        }
    }

    private func bring(_ root: URL) async -> Bool {
        let store = AgentJobStore(dataRoot: root)
        do {
            for job in try store.jobs() where job.returnOwed == true {
                do { try await AgentJobs.wake(job, store: store, dataRoot: root) }
                catch { give(error.localizedDescription, to: job.id, root) }
            }
            guard try !store.jobs().contains(where: { $0.returnOwed == true }) else { return false }
        } catch { return false }
        watches[root] = nil
        reasons[root] = nil
        Fault.moved(.contacts)
        return true
    }

    private func give(_ why: String, to job: String, _ root: URL) {
        guard reasons[root, default: [:]].updateValue(why, forKey: job) != why else { return }
        Fault.moved(.contacts)
    }
}
