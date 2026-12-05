import Foundation
import CoreGraphics
import PersistenceCore
// Blueprint: | `MacScreenCaptureSource.swift` | Mac screen capture scope, image and failure contracts |

// Fuse pixels and AX structure so marks address captured elements rather than guessed coordinates. Use the shared injection-free AX walker for
// complete secret inspection; keep geometry and budgeting pure over value types. Marks provide references, never authority; dispatch policy, grants,
// switches and driver admission still gate effects.
public enum MacScreenCaptureScope: String, Sendable, Equatable {
    case focusedWindow = "focused_window"
}
/// Captured bounds share AX’s global top-left screen-point space so image translation remains exact.
public struct MacScreenShot: Sendable {
    public let capture: MacImageCapture?
    public let bounds: MacAXFrame
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let cgImage: CGImage?
    public init(bounds: MacAXFrame, pixelWidth: Int, pixelHeight: Int, cgImage: CGImage? = nil, capture: MacImageCapture? = nil) {
        self.capture = capture
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.cgImage = cgImage
    }
}
public enum MacScreenCaptureFailure: Sendable, Equatable, Error, LocalizedError {
    case screenRecordingNotTrusted, noDisplay, captureFailed, encodeFailed, exceedsByteCap
    case operationFailed(String, String)
    public var rawValue: String {
        switch self {
        case .screenRecordingNotTrusted: "screen_recording_not_trusted"
        case .noDisplay: "no_display"
        case .captureFailed: "capture_failed"
        case .encodeFailed: "image_encode_failed"
        case .exceedsByteCap: "image_exceeds_byte_cap"
        case .operationFailed: "capture_failed"
        }
    }
    public var errorDescription: String? {
        switch self {
        case .screenRecordingNotTrusted: "NativeAgent lacks the macOS Screen Recording grant."
        case .noDisplay: "No display is available to capture."
        case .captureFailed: "The screen capture source returned no usable image."
        case .encodeFailed: "The captured image could not be encoded."
        case .exceedsByteCap: "The image exceeds the delivery byte limit."
        case .operationFailed(let operation, let cause): "\(operation): \(cause)"
        }
    }
    public func remedy(app: String? = nil, part: String? = nil) -> JSONValue {
        let args: [String: JSONValue] = app.map { ["app": .string($0)] } ?? [:]
        switch self {
        case .screenRecordingNotTrusted:
            return MacFourVerbsReply.permissionRemedy("privacy:screenRecording", name: "Screen Recording")
        case .noDisplay:
            return Repair.why(owner: "Mac display availability", tap: "Mac > connected display",
                instruction: "Connect or wake a display before requesting pixels; no display was available to capture.")
        case .exceedsByteCap:
            return Repair.reconcile(
                instruction: """
                    The image exceeds the delivery limit. Inspect mac.look's region selector, then request a smaller named part rather than the same \
                    capture.
                    """,
                nextCall: .object(["tool": .string("app"), "input": .object(["find": .string("mac.look")])]))
        case .encodeFailed:
            return Repair.reconcile(
                instruction: "Image encoding failed. Inspect the app's menu without capturing pixels; encoding needs repair before another image request.",
                nextCall: .object(["tool": .string("app"), "input": .object([
                    "action": .string("mac.menu"), "args": .object(args)])]))
        case .captureFailed, .operationFailed:
            return Repair.reconcile(
                instruction: """
                    \(errorDescription ?? rawValue). Inspect the app's menu without capturing pixels to establish available controls; correct the capture \
                    failure before another image request.
                    """,
                nextCall: .object(["tool": .string("app"), "input": .object([
                    "action": .string("mac.menu"), "args": .object(args)])]))
        }
    }
}
/// Screen Recording is separate from Accessibility; preflight reads it without prompting, and only the user initiates the grant.
public protocol MacScreenCaptureSource: Sendable {
    func isScreenRecordingTrusted() -> Bool
    func capture(rect: MacAXFrame?, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure>
    /// Exact-window capture cannot substitute a desktop crop when identity is unavailable.
    func capture(window: MacAXWindowIdentity, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure>
    /// Composite capture shares one enumeration and selects exact window numbers, never same-frame siblings.
    func windowCapture(context: MacOperationContext) async -> MacScreenWindowCapture
}
public typealias MacScreenWindowCapture = @Sendable (_ windowNumber: Int, _ maxPixelWidth: Int) async -> Result<MacScreenShot, MacScreenCaptureFailure>
