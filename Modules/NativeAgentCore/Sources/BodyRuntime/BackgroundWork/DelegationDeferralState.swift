import Foundation
// Blueprint: | `DelegationDeferralState.swift` | Retain retry and notice-check deadlines |

actor DelegationDeferralState {
    private var replyReconciliationPending = true
    private(set) var deskWaitCheckStartedAt: Date?
    private(set) var staleNoticeCheckStartedAt: Date?
    private var iosFailures: [URL: String] = [:]
    private var iosFailuresLoaded = false
    func updateIOSFailures(_ claims: [(path: URL, at: String)], changedPath: URL?) throws -> [(path: URL, at: String)] {
        guard changedPath == nil || iosFailuresLoaded else { throw CocoaError(.fileReadUnknown) }
        if let changedPath { iosFailures.removeValue(forKey: changedPath.standardizedFileURL) }
        else { iosFailures.removeAll() }
        for claim in claims { iosFailures[claim.path.standardizedFileURL] = claim.at }
        iosFailuresLoaded = true
        return iosFailures.map { (path: $0.key, at: $0.value) }
    }
    func requestReplyReconciliation() { replyReconciliationPending = true }
    func beginDeskWaitCheck() { deskWaitCheckStartedAt = Date() }
    func beginStaleNoticeCheck(at date: Date) { staleNoticeCheckStartedAt = date }
    func takeReplyReconciliation() -> Bool {
        defer { replyReconciliationPending = false }
        return replyReconciliationPending
    }
}
