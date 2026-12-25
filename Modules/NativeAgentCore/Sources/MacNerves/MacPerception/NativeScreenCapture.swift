import CoreVideo
import Foundation
import NativeAgentShared
import NativeAgentCore
import ScreenCaptureKit
import CoreGraphics
import AppKit
// Blueprint: | `NativeScreenCapture.swift` | The main display at physical resolution for chat and lossless PNG bytes for both kinds of screen capture |

public enum NativeScreenCapture {
    @concurrent public static func captureScreen() async throws -> Data {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw CaptureError.permissionRequired
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.current
        } catch {
            let reason = "SCShareableContent: \(error.localizedDescription)"
            ModuleLog.app("%@", "[screen-capture] failed: \(reason)")
            throw CaptureError.captureFailed(reason)
        }
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) else {
            throw CaptureError.noDisplay
        }

        let filter = SCContentFilter(
            display: display,
            excludingWindows: content.windows.filter {
                PersonOnlyWindows.isOwnProcess($0.owningApplication?.processID) || PersonOnlyWindows.contains(number: Int($0.windowID))
            }
        )
        let configuration = SCStreamConfiguration()
        guard let mode = CGDisplayCopyDisplayMode(mainID), mode.pixelWidth > 0, mode.pixelHeight > 0 else {
            throw CaptureError.geometryUnavailable
        }
        configuration.width = mode.pixelWidth
        configuration.height = mode.pixelHeight
        configuration.showsCursor = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA

        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
        } catch {
            let reason = "SCScreenshotManager: \(error.localizedDescription)"
            ModuleLog.app("%@", "[screen-capture] failed: \(reason)")
            throw CaptureError.captureFailed(reason)
        }

        guard image.width == configuration.width, image.height == configuration.height else {
            throw CaptureError.geometryUnavailable
        }
        return try png(image)
    }

    public enum CaptureError: LocalizedError {
        case permissionRequired
        case noDisplay
        case geometryUnavailable
        case encodingFailed
        case captureFailed(String)

        public var errorDescription: String? {
            switch self {
            case .permissionRequired:
                return "Screen Recording permission is required for NativeAgent. Enable it in System Settings, then restart NativeAgent if macOS asks."
            case .noDisplay:
                return "NativeAgent could not find a display to capture."
            case .geometryUnavailable:
                return "NativeAgent could not establish the screen's physical pixel dimensions."
            case .encodingFailed:
                return "NativeAgent captured the screen but could not encode it as an image."
            case .captureFailed:
                return "NativeAgent couldn't capture the screen. Try again in a moment."
            }
        }
    }

    static func png(_ image: CGImage) throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else { throw CaptureError.encodingFailed }
        return data
    }
}
