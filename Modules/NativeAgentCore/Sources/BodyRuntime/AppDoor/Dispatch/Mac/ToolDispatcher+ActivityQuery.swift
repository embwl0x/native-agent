import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import DeskCore
import ProviderRouting
import MacNerves
import NativeAgentShared
// Blueprint: | `ToolDispatcher+ActivityQuery.swift` | `ToolDispatcher`: Bound reads by capture and origin gates. |

extension ToolDispatcher {
    func activityCaptureEnabled(turn: Turn?, surface: String) async -> Bool {
        guard let policy = try? ActivityPolicyStore(dataRoot: dataRoot).loadChecked() else {
            return false
        }
        guard policy.captureEnabled else { return false }
        if policy.allowModelAccess { return true }
        return await fullMacYoloAdmitted(turn: turn, surface: surface)
    }

    private func activityQueryFailure(_ error: ActivityQueries.QueryError, argumentPath: String = "$") -> ToolFailureError {
        let file = ActivityPolicyStore(dataRoot: dataRoot).fileURL
        switch error {
        case .captureDisabled:
            return ToolFailureError(error.description, effects: .none, owner: file.path,
                tap: "Trust > Activity capture > Record which apps you use", personDecides: true,
                code: "activity_capture_disabled", status: .refused,
                instruction: "Only the user can enable activity capture; enabling cannot recover activity from while it was off.")
        case .modelAccessDisabled:
            return ToolFailureError(error.description, effects: .none, owner: file.path,
                tap: "Trust > Activity capture > Let me answer from activity history", personDecides: true,
                code: "activity_model_access_disabled", status: .refused,
                instruction: "Only the user can enable activity model access.")
        case .remoteSurfaceRefused:
            return ToolFailureError(error.description, effects: .none, owner: "Full Mac authority for this request",
                tap: "NativeAgent > Chat", personDecides: true, code: "activity_surface_denied", status: .refused,
                instruction: "Ask in NativeAgent's Mac chat; activity model access is required there without admitted Full Mac.")
        case .policyChanged:
            return ToolFailureError(error.description, effects: .none, owner: file.path,
                code: "activity_policy_changed", status: .refused, instruction: "Check the current Activity capture settings.")
        case .policyUnavailable:
            return ToolFailureError(error.description, effects: .none, owner: file.path,
                tap: "Finder > Go > Go to Folder > \(file.deletingLastPathComponent().path) > activity_policy.json > Open With > TextEdit",
                code: "activity_policy_unavailable",
                instruction: "Ask the user to preserve the original bytes and repair this policy without changing saved choices.")
        case .historyCorrupt:
            return ToolFailureError(error.description, effects: .none,
                owner: ActivityWatchPaths.databaseURL(dataRoot: dataRoot).path, code: "activity_history_corrupt",
                instruction: "Preserve the saved activity database for repair.", recovery: .repair)
        case .badRange:
            return ToolFailureError(error.description + " Correct \(argumentPath).", argumentPath: argumentPath,
                accepted: "A timezone recognized by macOS and a supported range, or finite from/to instants with from < to and at most 366 days between them.",
                effects: .none, code: "activity_range_invalid",
                instruction: "Correct the named argument before asking for activity history.", recovery: .correctArguments)
        }
    }

    func impl_activity_query_tool(turn: Turn,
        tool: String,
        input: [String: JSONValue],
        surface: String
    ) async throws -> JSONValue {
        guard tool == "activity_query" else {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher: '\(tool)' has no Swift activity-query implementation"
            )
        }
        let fullMacAdmitted = await fullMacYoloAdmitted(turn: turn, surface: surface)
        guard fullMacAdmitted || !ActivityQueries.isRefusedSurface(surface) else {
            throw activityQueryFailure(.remoteSurfaceRefused(surface: surface))
        }

        let timezone: TimeZone
        if let requestedTimezone = input["timezone"]?.trimmedString {
            guard let resolved = TimeZone(identifier: requestedTimezone) else {
                throw activityQueryFailure(.badRange(
                        "unknown IANA timezone \"\(requestedTimezone)\""
                    ), argumentPath: "$.timezone")
            }
            timezone = resolved
        } else {
            timezone = .current
        }
        var calendar = Calendar.current
        calendar.timeZone = timezone
        let now = Date()

        let range: (from: Double, to: Double)
        if let fromRaw = input["from"]?.trimmedString ?? ToolArguments.integerArgument(input["from"]).map(String.init) {
            guard let from = ActivityQueries.parseInstant(fromRaw, calendar: calendar, now: now) else {
                throw activityQueryFailure(.badRange(
                        "could not read `from` = \"\(fromRaw)\". Accepted: a calendar word such as today, epoch seconds, "
                        + "an ISO-8601 instant, or YYYY-MM-DD."
                    ), argumentPath: "$.from")
            }
            let toRaw = input["to"]?.trimmedString ?? ToolArguments.integerArgument(input["to"]).map(String.init)
            let to: Double
            if let toRaw {
                guard let parsed = ActivityQueries.parseInstant(toRaw, calendar: calendar, now: now) else {
                    throw activityQueryFailure(.badRange(
                            "could not read `to` = \"\(toRaw)\". Accepted: a calendar word such as today, epoch seconds, "
                            + "an ISO-8601 instant, or YYYY-MM-DD."
                        ), argumentPath: "$.to")
                }
                to = parsed
            } else {
                to = now.timeIntervalSince1970
            }
            range = (from, to)
        } else {
            let name = input["range"]?.trimmedString ?? ActivityQueries.defaultRange
            guard let resolved = ActivityQueries.resolveRange(
                named: name, calendar: calendar, now: now
            ) else {
                throw activityQueryFailure(.badRange(
                        "unknown range \"\(name)\". Accepted: \(ActivityQueries.namedRanges.joined(separator: ", ")) — or pass explicit `from`/`to`."
                    ), argumentPath: "$.range")
            }
            range = resolved
        }

        let service = ActivityQueries(dataRoot: dataRoot)
        do {
            return try await service.run(ActivityQueries.Request(
                from: range.from,
                to: range.to,
                bundleID: input["bundle_id"]?.trimmedString,
                timezone: timezone,
                rowCap: turn.reach.rows(ToolArguments.integerArgument(input["limit"]), usual: ActivityQueries.maxRows, most: ActivityQueries.maxRows)
            ), fullMacAdmitted: fullMacAdmitted)
        } catch let error as ActivityQueries.QueryError {
            throw activityQueryFailure(error)
        }
    }
}
