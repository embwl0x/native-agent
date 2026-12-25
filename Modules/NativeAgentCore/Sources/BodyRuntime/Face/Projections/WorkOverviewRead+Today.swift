import NativeAgentShared
// Blueprint: | `WorkOverviewRead+Today.swift` | Select Today's conversations |

extension WorkOverviewRead {
    static let sessionsScanned = 8

    static func todaySessionIDs(_ sessions: [NativeAgentShared.ChatSession]) -> [String] {
        sessions
            .filter { $0.archived != true }
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
            .prefix(WorkOverviewRead.sessionsScanned)
            .map(\.id)
    }
}
