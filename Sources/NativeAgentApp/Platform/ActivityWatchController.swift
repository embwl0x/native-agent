import BodyRuntime
import MacNerves
import Foundation

// Blueprint: | `ActivityWatchController.swift` | `ActivityWatchController`: Capture watch binding and privacy-safe issue notifications |

enum ActivityCaptureIssueNotificationPresentation {
    static func notification(for issue: ActivityCaptureIssue) -> (title: String, body: String)? {
        guard issue.severity == .critical else { return nil }
        return (
            title: "Activity capture needs attention",
            body: "A capture-stop or data-retention failure was recorded. Open Trust → Activity capture to review it."
        )
    }
}

extension ActivityWatchController {
    static let shared = ActivityWatchController(
        errorMessage: { UserFacingError.message($0, action: $1) },
        errorCause: { UserFacingError.cause($0, action: $1) },
        criticalIssueNotifier: { issue in
            guard let notification = ActivityCaptureIssueNotificationPresentation.notification(for: issue) else { return }
            NativeAgentNotifications.reportActivityIssue(issue.id, title: notification.title, body: notification.body)
        }
    )
}
