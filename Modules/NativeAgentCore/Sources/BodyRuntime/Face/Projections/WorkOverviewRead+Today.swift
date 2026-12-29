import NativeAgentShared
// Blueprint: | `WorkOverviewRead+Today.swift` | Select Today's conversations |

extension WorkOverviewRead {
    static let sessionsScanned = 8

    static func todaySessionIDs(_ sessions: [NativeAgentShared.ChatSession]) -> [String] {
        sessions
            .filter { $0.archived != true }
            .recentFirst()
            .prefix(WorkOverviewRead.sessionsScanned)
            .map(\.id)
    }
}
