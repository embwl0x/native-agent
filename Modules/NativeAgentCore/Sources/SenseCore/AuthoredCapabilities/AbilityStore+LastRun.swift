import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AbilityStore+LastRun.swift` | How an ability's last run went, read from its own row: what failed, since when, who steered it and the remedy; a run of the selected version that goes well ends it |

extension AbilityStore {
    public static let lastRunDidChange = Notification.Name("NativeAgent.AbilityStore.LastRunDidChange")

    package struct RunSteering: TurnPart, Sendable {
        package static let unset: RunSteering? = nil
        let id: String
        let steeredBy: [String]

        package init(id: String, steeredBy: [String]) {
            self.id = id
            self.steeredBy = steeredBy
        }
    }

    package struct FailedRun: Sendable {
        package let words: String
        package let since: Date?
        package let remedy: JSONValue
        package let steeredBy: [String]?
    }

    package static func failedRun(_ row: [String: JSONValue], version: JSONValue?) -> FailedRun? {
        guard let run = row["lastRun"]?.objectValue, let version, row["lastRunVersion"] == version, fails(run) else { return nil }
        let fault = run["error"]?.objectValue ?? run["stopped"]?.objectValue ?? run
        let words = run["said_failed"]?.stringValue ?? fault["message"]?.stringValue ?? fault["detail"]?.stringValue ?? run["error"]?.stringValue
        return FailedRun(words: words.map(ContextSecretContentPolicy.redactedFragment) ?? fault["reason"]?.stringValue ?? run["outcome"]?.stringValue ?? "",
            since: (run["failed_since"] ?? run["at"])?.stringValue.flatMap(NativeTimestampFormat.parseISO8601),
            remedy: run["stopped"]?.objectValue?["remedy"] ?? run["remedy"] ?? .null,
            steeredBy: run["steered_by"]?.arrayValue.map { $0.compactMap(\.stringValue) })
    }

    static func saidFailed(_ receipt: JSONValue) -> String? {
        guard var said = returned(receipt), said["ok"] == .bool(false) else { return nil }
        let asks = said["needs_me"] ?? .null, error = said["error"] ?? .null
        guard asks == .null || asks == .bool(false),
              error != .null || [nil, "error", "failed"].contains(said["status"]?.stringValue) else { return nil }
        said["ok"] = nil
        let named = [error.objectValue?["message"], error, said["message"], said["detail"], said["reason"]].compactMap { $0?.nonemptyString }.first
        let whole = said.isEmpty ? nil : (try? JSONValue.object(said).serialize(pretty: false))
        let words = named ?? whole ?? "It answered that it did not work, and did not say why."
        return String(ContextSecretContentPolicy.redactedFragment(words).prefix(500))
    }

    static func fails(_ run: [String: JSONValue]) -> Bool {
        if run["said_failed"] != nil { return true }
        let fault = run["error"]?.objectValue ?? run["stopped"]?.objectValue ?? run
        return ["error", "cut"].contains(retainedRunOutcome(run)) && fault["reason"] != .string("cancelled")
    }

    static func ranClean(_ calls: [JSONValue]) -> Bool {
        calls.allSatisfy {
            let row = $0.objectValue
            return ["ok", "answered"].contains(row?["status"]?.stringValue) && ![JSONValue.string("held"), .string("not_run")].contains(row?["execution"] ?? .null)
                && ![JSONValue.string("unknown"), .string("partial")].contains(row?["effects"] ?? .null)
        }
    }
}
