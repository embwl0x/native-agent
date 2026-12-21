import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `RepairDebt+Ability.swift` | Match a failed ability's input and reached calls to the run witnessed by its own dispatch |

extension RepairDebt {
    package final class RunCapture: TurnPart, Sendable {
        package static let unset: RunCapture? = nil
        private let act: String
        private let id: String
        private let held = Mutex<(stamp: JSONValue, run: AbilityRun)?>(nil)

        package init(act: String, id: String) {
            self.act = act
            self.id = id
        }

        func record(_ run: AbilityRun, act: String?, stamp: JSONValue?) {
            guard act == self.act, run.id == id, let stamp else { return }
            held.withLock { $0 = (stamp, run) }
        }

        package func run(for result: JSONValue, enclosing: Turn) -> AbilityRun {
            let fields = result.objectValue
            let stamp = fields?["ability_run"] ?? fields?["result"]?.objectValue?["ability_run"]
            guard let recorded = held.withLock({ $0 }), recorded.stamp == stamp else { return AbilityRun(id: id) }
            enclosing[RunCapture.self]?.record(recorded.run, act: enclosing.act, stamp: stamp)
            return recorded.run
        }
    }

    public struct AbilityRun: Codable, Sendable, Equatable {
        let id: String
        let version: String?
        let input: String?
        let path: [String]
        let line: Int64?
        let stoppedAtCall: Bool
        let confirmed: Bool

        package init(id: String, version: String? = nil, input: String? = nil, calls: [JSONValue] = [],
                     fault: Int64? = nil, completed: Bool = false) {
            self.id = id
            self.version = version
            self.input = input
            let steps = calls.compactMap { row -> String? in
                guard let name = row.objectValue?["call"]?.nonblankString, !name.contains("[redacted]"),
                      let line = row.objectValue?["line"]?.integer, line > 0 else { return nil }
                return SHA256Hex.of(utf8: "\(line):\(name)")
            }
            path = steps.count == calls.count ? steps : []
            line = calls.last?.objectValue?["line"]?.integer
            stoppedAtCall = fault == Int64(calls.count) && !calls.isEmpty && calls.last?.objectValue?["status"] != .string("ok")
            confirmed = completed && calls.allSatisfy {
                let row = $0.objectValue
                return row?["status"] == .string("ok") && row?["execution"] != .string("held") && row?["execution"] != .string("not_run")
                    && row?["effects"] != .string("unknown") && row?["effects"] != .string("partial")
            }
        }
    }

    struct FailedOperation: Codable, Equatable, Sendable {
        let id: String
        let version: String?
        let input: String?
        let path: String
        let count: Int
        let line: Int64?
        let stoppedAtCall: Bool

        init(_ run: AbilityRun) {
            id = run.id
            version = run.version
            input = run.input
            path = SHA256Hex.of(utf8: run.path.joined())
            count = run.path.count
            line = run.line
            stoppedAtCall = run.stoppedAtCall
        }

        var encoded: String {
            guard let data = try? JSONEncoder().encode(self) else { return "unavailable" }
            return String(decoding: data, as: UTF8.self)
        }

        var words: String {
            guard input != nil, count > 0, let line else { return Self.unknown }
            return "Reached call \(count) at line \(line)."
        }

        static let unknown = "The record cannot identify the failed operation. Judge this repair before letting it go."

        func compare(_ run: AbilityRun) -> (accepted: Bool, words: String) {
            guard let input, let version else { return (false, Self.unknown) }
            guard id == run.id else { return (false, "A different ability succeeded.") }
            guard let given = run.input, let revision = run.version else {
                return (false, "The later run lacks evidence of the failed operation.")
            }
            let change = version == revision ? "" : " The implementation changed."
            let inputs = input == given ? "" : " The input also changed."
            guard count > 0, !run.path.isEmpty else {
                return (false, "The calls cannot be compared. Judge whether this resolved the failure." + inputs + change)
            }
            guard run.path.count >= count, stoppedAtCall || run.path.count == count,
                  SHA256Hex.of(utf8: run.path.prefix(count).joined()) == path else {
                return (false, "A different call path ran. The failed path remains unconfirmed." + inputs + change)
            }
            guard input == given else {
                return (false, "The input changed. Judge whether it corrected the same case." + change)
            }
            guard run.confirmed else { return (false, "The run finished without confirming the reached calls." + change) }
            return (true, version == revision
                ? "The same input and calls succeeded under unchanged code. Outside conditions may have changed."
                : "The same input and calls succeeded under a revised implementation.")
        }
    }

    package static let comparison = "ability recovery: "

    package func recovery(by action: String, run: AbilityRun?) -> (accepted: Bool, words: String?) {
        guard concerns(action) else { return (false, nil) }
        guard requiresRun || run != nil && operation == action else { return (true, nil) }
        guard operation == action else { return (false, nil) }
        guard let failed else { return (false, FailedOperation.unknown) }
        guard let run else { return (false, "The later success has no matching run evidence.") }
        let result = failed.compare(run)
        return (result.accepted, result.words)
    }
}
