import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MorningBriefSources.swift` | Checked brief sources; unread notes read ForPerson's in-memory inbox |

public struct MorningBriefSources: Sendable {
    let root: URL
    let now: Date
    let worklogPath: URL?

    public init(root: URL, now: Date, worklogPath: URL?) {
        self.root = root; self.now = now
        self.worklogPath = worklogPath
    }

    @concurrent public func packet() async throws -> JSONValue {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "EEEE, MMMM d"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) else {
            throw TriggerSchedulerError.persistenceFailure("brief_calendar_unavailable: cannot determine the previous local day")
        }
        let packet = JSONValue.object([
            "operation": .string("brief"), "dayLabel": .string(formatter.string(from: now)),
            "now": .string(NativeTimestampFormat.fractionalUTCOffset(now)),
            "yesterday": .string(NativeTimestampFormat.fractionalUTCOffset(yesterday)),
            "desk": await desk(), "worklog": worklog(),
            "inbox": await inbox(),
            "sessions": sessions(),
        ])
        try Task.checkCancellation()
        return packet
    }

    private func desk() async -> JSONValue {
        do {
            let state = try await DeskStore(dataRoot: root).liveState()
            return .object(["state": .string("ready"),
                "statuses": .array(state.items.map { .string($0.status.rawValue) }),
                "body": .string(NativeAppSecretRedactor.redactText(DeskPage.render(state, now: now)))])
        } catch { return unavailable(error) }
    }

    private func sessions() -> JSONValue {
        do {
            let index = try ChatSessionIndexFile.readSessionsReportingInvalidRows(at: DataRootPaths.chatSessionIndex(in: root))
            var available = !index.hasInvalidRows
            let rows = index.sessions.compactMap { session -> JSONValue? in
                if session.archived != true,
                   session.updatedAt.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) == nil {
                    available = false
                    return nil
                }
                var fields: [String: JSONValue] = ["title": .string(session.title)]
                fields["archived"] = session.archived.map(JSONValue.bool)
                fields["updatedAt"] = session.updatedAt.map(JSONValue.string)
                return NativeAppSecretRedactor.redactValue(.object(fields))
            }
            return .object(["state": .string(available ? "ready" : "unavailable"), "rows": .array(rows)])
        } catch { return unavailable(error) }
    }

    private func inbox() async -> JSONValue {
        do {
            let items = try await ForPerson.at(root).inbox()
            return .object(["state": .string("ready"),
                "unread": .int(Int64(items.filter { $0.status == "unread" }.count))])
        } catch { return unavailable(error) }
    }

    private func worklog() -> JSONValue {
        guard let worklogPath else { return .object(["state": .string("unconfigured")]) }
        do {
            guard let read = try DurableFiles.tailPhysicalLines(worklogPath, limit: .max, maxBytes: 128 * 1024)
            else { throw CocoaError(.fileReadNoSuchFile) }
            if read.leadingFragment, read.lines.count == 1, read.lines[0].count == read.bytesRead { throw CocoaError(.fileReadCorruptFile) }
            var rows: [JSONValue] = []
            var damaged = false
            for line in read.lines.dropFirst(read.leadingFragment ? 1 : 0) {
                guard let text = String(data: line, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard case .object(let row)? = try? JSONValue.parse(line),
                      case .string(let ts)? = row["ts"], NativeTimestampFormat.parseISO8601FractionalFirst(ts) != nil,
                      case .string(let summary)? = row["summary"] else { damaged = true; continue }
                rows.append(.object(["ts": .string(ts), "summary": .string(NativeAppSecretRedactor.redactText(summary))]))
            }
            return .object(["state": .string(damaged ? "unavailable" : "ready"), "rows": .array(rows)])
        } catch CocoaError.fileReadNoSuchFile { return .object(["state": .string("unconfigured")]) }
        catch { return unavailable(error) }
    }

    private func unavailable(_ error: Error) -> JSONValue {
        .object(["state": .string("unavailable"), "error": .string(NativeAppSecretRedactor.redactText(error.localizedDescription))])
    }
}
