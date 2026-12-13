import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `BodyFollowHistory.swift` | Last eight follow outcomes per origin and the pages the window leaves in place |

actor BodyFollowHistory {
    private struct Trial: Codable, Sendable {
        let id: UUID?
        let landing: String
        let outcome: FollowOutcome
    }
    private typealias History = [String: [Trial]]
    private let file: URL
    private let journal: URL
    private let feed: SettingsFeedProjection
    private let latest = LatestRead()
    private var connection: UUID?
    private var reportedReadIssue = false

    init(dataRoot: URL, feed: SettingsFeedProjection) {
        file = dataRoot.appendingPathComponent("mind/follow.json")
        journal = FollowSettlement.journal(in: dataRoot)
        self.feed = feed
    }

    private func read() throws -> History {
        do {
            let history = try JSONDecoder().decode(History.self, from: Data(contentsOf: file))
            reportedReadIssue = false
            return history
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            reportedReadIssue = false
            return [:]
        } catch {
            if !reportedReadIssue {
                ModuleLog.app("Could not read mind/follow.json: %@", error.localizedDescription)
                reportedReadIssue = true
            }
            throw error
        }
    }

    func load(connection: UUID) async {
        self.connection = connection
        do { try await settle() }
        catch { ModuleLog.app("Could not load window follow history: %@", error.localizedDescription) }
    }

    func settle(through id: UUID? = nil) async throws {
        do {
            let pending = try FollowSettlement.pending(at: journal)
            if pending.isEmpty, id == nil {
                _ = await latest.read({ Result { try read() } }) { result in
                    switch result {
                    case .success(let history): publish(history)
                    case .failure: publishUnavailable()
                    }
                }
                return
            }
            var history = try read()
            if let id, !pending.contains(where: { $0.id == id }), !history.values.contains(where: { $0.contains { $0.id == id } }) {
                throw PartCallError(code: "follow_settlement_missing", message: "The window follow outcome is unavailable.")
            }
            var changed = false
            for (origin, reports) in Dictionary(grouping: pending, by: \.origin) {
                let trials = history[origin, default: []]
                let committed = reports.lastIndex { $0.id == trials.last?.id }
                let new = reports.dropFirst(committed.map { $0 + 1 } ?? 0)
                guard !new.isEmpty else { continue }
                let received = new.map { Trial(id: $0.id, landing: $0.landing, outcome: $0.outcome) }
                history[origin] = Array((trials + received).suffix(8))
                changed = true
            }
            if changed {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(history).write(to: file, options: .atomic)
            }
            latest.write { publish(history) }
        } catch {
            latest.write { publishUnavailable() }
            throw error
        }
    }

    private func publishUnavailable() {
        feed.updateWindow(.init(issue: "Window follow history is unavailable.", connection: connection))
    }

    private func publish(_ history: History) {
        let origins = history.filter { !$0.value.isEmpty }
        var sampling: [String: Double] = [:]
        let leaves = origins.compactMap { origin, trials -> String? in
            let hits = trials.filter { $0.outcome == .tookBack }.count
            guard Expectation.stands(hits: hits, tries: trials.count, cHit: 1, cMiss: 1).stands else { return nil }
            sampling[origin] = Expectation.withholding(tries: trials.count, hits: hits)
            return origin
        }
        feed.updateWindow(.init(leaves: leaves.sorted(), sampling: sampling, connection: connection))
    }
}
