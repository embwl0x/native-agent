import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ActivityQueries.swift` | `ActivityQueries.run`: gated activity reads, current-policy re-filtering, bounded rows and honest truncation |

public struct ActivityQueries: Sendable {
    public static let maxRows = ActivityRollups.answerRowCap

    public enum QueryError: Error, CustomStringConvertible, Equatable {
        case captureDisabled
        case modelAccessDisabled
        case policyUnavailable(String)
        case historyCorrupt(detail: String)
        case remoteSurfaceRefused(surface: String)
        case badRange(String)

        public var description: String {
            switch self {
            case .captureDisabled:
                return """
                activity_capture_disabled: Activity capture is off. Only the user can enable \
                Trust > Features > Activity capture > Record which apps you use. This action \
                cannot read history while capture is off; enabling cannot recover activity \
                from when it was off.
                """
            case .modelAccessDisabled:
                return """
                    activity_model_access_disabled: This request has neither activity model access nor admitted Full Mac authority. \
                    Only the user can enable Trust > Features > My access > Let me answer from activity history.
                    """
            case .policyUnavailable(let detail):
                return """
                    activity_policy_unavailable: \(detail). Ask the user to repair the saved activity policy from its retained bytes, \
                    preserving every saved choice; history access remains blocked until it is readable.
                    """
            case .historyCorrupt(let detail):
                return "activity_history_corrupt: \(detail)"
            case .remoteSurfaceRefused(let surface):
                return """
                activity_surface_denied: Activity history is refused on '\(surface)' without \
                admitted Full Mac authority. Ask in NativeAgent's Mac chat; activity model \
                access is also required there without Full Mac.
                """
            case .badRange(let detail):
                return "activity_range_invalid: \(detail)"
            }
        }
    }

    private let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }


    public static func isRefusedSurface(_ surface: String) -> Bool {
        let id = surface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !["chat", "observatory", "workshop", ""].contains(id)
    }


    public struct Request: Sendable, Equatable {
        public var from: Double
        public var to: Double
        public var bundleID: String?
        public var timezone: TimeZone
        public var rowCap: Int

        public init(
            from: Double, to: Double, bundleID: String? = nil,
            timezone: TimeZone = .current,
            rowCap: Int = ActivityQueries.maxRows
        ) {
            self.from = from
            self.to = to
            self.bundleID = bundleID
            self.timezone = timezone
            self.rowCap = rowCap
        }
    }

    @concurrent public func run(_ request: Request, fullMacAdmitted: Bool = false) async throws -> JSONValue {
        let policy: ActivityPolicy
        do {
            policy = try ActivityPolicyStore(dataRoot: dataRoot).loadChecked()
        } catch {
            throw QueryError.policyUnavailable(error.localizedDescription)
        }
        guard policy.captureEnabled else { throw QueryError.captureDisabled }
        guard policy.allowModelAccess || fullMacAdmitted else { throw QueryError.modelAccessDisabled }
        guard request.from.isFinite, request.to.isFinite, request.to > request.from else {
            throw QueryError.badRange("the end of the range must be after its start")
        }
        guard request.to - request.from <= Self.maximumRangeSeconds else {
            throw QueryError.badRange("the requested range is longer than 366 days; ask for a shorter range")
        }

        let store = try await ActivitySpanStore.acquire(dataRoot: dataRoot)!
        let rollups = ActivityRollups(store: store, policy: policy)
        let rowCap = min(max(3, request.rowCap), Self.maxRows)
        let bundle: ActivityAnswerBundle
        do {
            bundle = try await rollups.answerBundle(
                from: request.from,
                to: request.to,
                timezone: request.timezone,
                rowCap: rowCap,
                bundleID: request.bundleID
            )
        } catch let error as ActivitySpanStore.InvalidStoredSpan {
            throw QueryError.historyCorrupt(
                detail: "A stored activity span has an invalid \(error.field). Retained history was left unchanged."
            )
        } catch let error as ActivityRollups.RollupError {
            switch error {
            case .sourceRowsExceeded:
                throw QueryError.badRange(error.localizedDescription)
            case .invalidEventCount:
                throw QueryError.historyCorrupt(detail: error.localizedDescription)
            }
        }
        return Self.encode(bundle, bundleIDFilter: request.bundleID, rowCap: rowCap, policy: policy)
    }


    static func encode(
        _ bundle: ActivityAnswerBundle,
        bundleIDFilter: String?,
        rowCap: Int,
        policy: ActivityPolicy
    ) -> JSONValue {
        let topJSON: [JSONValue] = bundle.topApps.rows.map { row in
            var out: [String: JSONValue] = [:]
            out["bundle_id"] = .string(row.bundleId)
            out["app_name"] = .string(row.appName)
            out["seconds"] = .double(row.seconds)
            out["span_count"] = .int(Int64(row.spanCount))
            out["event_count"] = .int(Int64(row.eventCount))
            return .object(out)
        }
        let bucketJSON: [JSONValue] = bundle.buckets.map { bucket in
            var out: [String: JSONValue] = [:]
            out["start"] = .double(bucket.start)
            out["end"] = .double(bucket.end)
            out["bundle_id"] = .string(bucket.bundleId)
            out["app_name"] = .string(bucket.appName)
            out["seconds"] = .double(bucket.seconds)
            out["span_count"] = .int(Int64(bucket.spanCount))
            out["event_count"] = .double(bucket.eventCount)
            return .object(out)
        }
        let exemplarJSON: [JSONValue] = bundle.exemplars.map { span in
            var out: [String: JSONValue] = [:]
            out["started_at"] = .double(span.startedAt)
            out["ended_at"] = span.endedAt.map { JSONValue.double($0) } ?? .null
            out["bundle_id"] = .string(span.bundleId)
            out["app_name"] = .string(span.appName)
            let title = policy.allowsTitleCapture(bundleID: span.bundleId) ? span.titleRedacted : nil
            out["title_redacted"] = title.map { JSONValue.string($0) } ?? .null
            out["seconds"] = .double(span.duration)
            out["event_count"] = .int(Int64(span.eventCount))
            out["close_reason"] = span.closeReason.map { JSONValue.string($0.rawValue) } ?? .null
            return .object(out)
        }

        var limits: [String: JSONValue] = [:]
        let titlesOn = policy.captureTitles && !policy.appNameOnlyMode
        limits["titles_recorded"] = .bool(titlesOn)
        limits["browser_titles_recorded"] = .bool(titlesOn && policy.browserTitlesEnabled)
        limits["app_name_only_mode"] = .bool(policy.appNameOnlyMode)
        limits["excluded_app_count"] = .int(Int64(policy.effectiveExcludedBundleIDs.count))
        limits["retention_days"] = .int(Int64(policy.retentionDays))
        limits["note"] = .string(
            "Excluded apps are filtered on read as well as at capture time, so this "
            + "answer omits them even for days when they were still being recorded. "
            + "Window titles, where recorded, are secret-redacted only — redaction "
            + "catches shaped secrets such as tokens and codes, it does not make a "
            + "title private."
        )

        var out: [String: JSONValue] = [:]
        out["status"] = .string("ok")
        out["from"] = .double(bundle.from)
        out["to"] = .double(bundle.to)
        out["timezone"] = .string(bundle.timezoneIdentifier)
        out["total_seconds"] = .double(bundle.totalSeconds)
        out["bundle_id_filter"] = bundleIDFilter.map { JSONValue.string($0) } ?? .null
        out["top_apps"] = .array(topJSON)
        out["buckets"] = .array(bucketJSON)
        out["exemplars"] = .array(exemplarJSON)
        out["truncated"] = .array(bundle.truncatedSections.map { JSONValue.string($0) })
        out["row_count"] = .int(Int64(topJSON.count + bucketJSON.count + exemplarJSON.count))
        out["row_cap"] = .int(Int64(rowCap))
        out["recording_limits"] = .object(limits)
        return .object(out)
    }


    private enum RollingRange: String, CaseIterable {
        case lastHour = "last_hour"
        case lastDay = "last_24_hours"
        case lastWeek = "last_7_days"
        case lastMonth = "last_30_days"
        case pastHour = "past_hour"
        case pastDay = "past_24_hours"
        case pastWeek = "past_week"
        case pastMonth = "past_month"
    }

    private static let thisWeekAlias = "this_week"
    package static let namedRanges = NativeTimestampFormat.DateWord.allCases.map(\.rawValue)
        + [thisWeekAlias] + RollingRange.allCases.map(\.rawValue)
    package static let defaultRange = NativeTimestampFormat.DateWord.today.rawValue

    public static func resolveRange(
        named name: String, calendar: Calendar, now: Date
    ) -> (from: Double, to: Double)? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let word = key == thisWeekAlias ? NativeTimestampFormat.DateWord.thisWeek.rawValue : key
        if let window = NativeTimestampFormat.dateWordWindow(word, now: now, calendar: calendar) {
            return (window.start.timeIntervalSince1970, (window.contains(now) ? now : window.end).timeIntervalSince1970)
        }
        guard let range = RollingRange(rawValue: key) else { return nil }
        let seconds: TimeInterval
        switch range {
        case .lastHour, .pastHour: seconds = 3600
        case .lastDay, .pastDay: seconds = 86_400
        case .lastWeek, .pastWeek: seconds = 7 * 86_400
        case .lastMonth, .pastMonth: seconds = 30 * 86_400
        }
        return (now.timeIntervalSince1970 - seconds, now.timeIntervalSince1970)
    }

    public static func parseInstant(_ value: String, calendar: Calendar, now: Date) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let window = NativeTimestampFormat.dateWordWindow(trimmed, now: now, calendar: calendar) {
            return window.start.timeIntervalSince1970
        }
        if let epoch = Double(trimmed), epoch.isFinite,
           epoch >= minimumSupportedEpoch, epoch <= maximumSupportedEpoch { return epoch }

        if let date = NativeTimestampFormat.parseISO8601FractionalFirst(trimmed) { return date.timeIntervalSince1970 }

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.isLenient = false
        if let date = dayFormatter.date(from: trimmed) { return date.timeIntervalSince1970 }
        return nil
    }

    public static let maximumRangeSeconds: Double = 366 * 86_400
    private static let minimumSupportedEpoch: Double = 0
    private static let maximumSupportedEpoch: Double = 32_503_680_000
}
