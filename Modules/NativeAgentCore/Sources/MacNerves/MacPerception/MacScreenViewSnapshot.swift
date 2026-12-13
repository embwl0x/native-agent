import Foundation
// Blueprint: | `MacScreenViewSnapshot.swift` | View ID, time, scope, app/window, logical bounds and marks. FusedView reply owns text and pixel geometry. |

public struct MacScreenViewSnapshot: Sendable, Equatable {
    public let viewId: String
    public let capturedAt: Date
    public let scope: MacScreenCaptureScope
    public let bounds: MacAXFrame
    public let appName: String?
    public let windowTitle: String?
    public let marks: [MacScreenViewMark]
    public let windowIdentity: MacAXWindowIdentity?
    public init(
        viewId: String,
        capturedAt: Date,
        scope: MacScreenCaptureScope,
        bounds: MacAXFrame,
        appName: String?,
        windowTitle: String?,
        marks: [MacScreenViewMark],
        windowIdentity: MacAXWindowIdentity? = nil
    ) {
        self.viewId = viewId
        self.capturedAt = capturedAt
        self.scope = scope
        self.bounds = bounds
        self.appName = appName
        self.windowTitle = windowTitle
        self.marks = marks
        self.windowIdentity = windowIdentity
    }
    public func mark(_ number: Int) -> MacScreenViewMark? {
        marks.first { $0.mark == number }
    }
}
