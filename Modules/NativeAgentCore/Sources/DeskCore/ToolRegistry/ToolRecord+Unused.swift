import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ToolRecord+Unused.swift` | An ability of the agent's own that is on and has not run for a month: when it last ran, or since when it stands without a run |

extension ToolRecord {
    package struct Unused: Sendable {
        package let ran: Date?
        package let since: Date
    }

    package func unused(at now: Date) -> Unused? {
        guard status == "active", candidateDigest == nil, !id.hasPrefix("native-"), validationStatus != "bundled",
              fields["face"]?.objectValue?["projection"] != .bool(true) else { return nil }
        func time(_ value: String?) -> Date? { NativeTimestampFormat.parseOptionalISO8601FractionalFirst(value) }
        let ran = time(lastUsedAt)
        let changes: [String?] = [createdAt, updatedAt, fields["enabledAt"]?.stringValue, fields["promotedAt"]?.stringValue]
        let stood = changes.compactMap { time($0) }.max()
        guard let since = ran ?? stood, now.timeIntervalSince(max(since, stood ?? since)) >= 30 * 86_400 else { return nil }
        return Unused(ran: ran, since: since)
    }
}
