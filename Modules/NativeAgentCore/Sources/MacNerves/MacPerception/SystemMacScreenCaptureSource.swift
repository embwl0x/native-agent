import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import NativeAgentCore
import NativeAgentShared
import ScreenCaptureKit
// Blueprint: | `SystemMacScreenCaptureSource.swift` | Bounded ScreenCaptureKit capture and callback settlement; a window is pictured by its native number and never without one, each of its app's own pop-ups over it (lists, menus) is pictured the same way and laid on it, and none is cut at a screen's edge; a screen's records every window it shows but the system's own chrome; an area can be taken of one app's own windows alone (`capture(rect:of:)`); a window that could not be pictured says where it stands |

struct MacScreenCaptureValue<Value>: @unchecked Sendable {
    let value: Value
}

func macScreenCaptureWait<Value>(
    context: MacOperationContext, issue: (@escaping @Sendable (Value?, Error?) -> Void) -> Void) async throws -> Value {
    try Task.checkCancellation()
    let request = ContinuationOnce<Result<MacScreenCaptureValue<Value>, Error>>()
    issue { value, error in
        if let error { request.resume(.failure(error)) }
        else if let value { request.resume(.success(MacScreenCaptureValue(value: value))) }
        else { request.resume(.failure(CocoaError(.coderValueNotFound))) }
    }
    let result = await request.wait(budget: context.waitBudget, cancellingWith: .failure(context.cancellationError))
    try Task.checkCancellation()
    return try result.get().value
}

public struct SystemMacScreenCaptureSource: MacScreenCaptureSource {
    public init() {}

    public func isScreenRecordingTrusted() -> Bool {
        SystemPermissionPreflight.heldByThisProcess(.screenRecording)
    }

    private static func popups(over window: SCWindow, among windows: [SCWindow]) -> [SCWindow] {
        let near = window.frame.insetBy(dx: -8, dy: -8)
        let shown = SystemMacVisualObstructionProbe.windows()
        guard let own = shown.first(where: { $0.number == Int(window.windowID) }) else { return [] }
        let front = shown.prefix { $0.number != own.number }.filter { $0.ownerPID == own.ownerPID && $0.alpha > 0.05 && $0.shared }
        return front.compactMap { over in windows.first { Int($0.windowID) == over.number } }.filter { other in
            !other.frame.isEmpty && other.frame.intersects(near)
                && (other.windowLayer > window.windowLayer || (other.title ?? "").isEmpty)
        }
    }

    private static func picture(of window: SCWindow, context: MacOperationContext) async throws -> (record: MacVisualWindowRecord, image: CGImage) {
        try Task.checkCancellation()
        guard let record = SystemMacVisualObstructionProbe.windows(including: window.windowID).first(where: { $0.number == Int(window.windowID) }),
              MacAXWindowIdentity.rectsMatch(record.frame, MacAXFrame(window.frame)) else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "The selected window changed before capture; read it again.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let rect = filter.contentRect
        let scale = max(1, min(Double(filter.pointPixelScale), 4))
        configuration.width = max(1, Int((rect.width * scale).rounded()))
        configuration.height = max(1, Int((rect.height * scale).rounded()))
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let image: CGImage = try await macScreenCaptureWait(context: context) { receive in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration, completionHandler: receive)
        }
        try Task.checkCancellation()
        return (record, image)
    }

    private static func windowImage(_ window: SCWindow, among windows: [SCWindow], context: MacOperationContext) async throws -> MacScreenShot {
        guard let owner = window.owningApplication else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "The window's process identity is unavailable; read the app again.")
        }
        guard !PersonOnlyWindows.isOwnProcess(owner.processID) else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "NativeAgent's own windows are pictured only by mac.look app:\"NativeAgent\".")
        }
        let main = try await picture(of: window, context: context)
        var layers = [(record: main.record, frame: window.frame, image: main.image)]
        for popup in popups(over: window, among: windows).reversed() {
            do {
                let over = try await picture(of: popup, context: context)
                layers.append((record: over.record, frame: popup.frame, image: over.image))
            } catch where !Task.isCancelled && SystemMacVisualObstructionProbe.windows(including: popup.windowID).first?.onScreen != true { continue }
        }
        let capture = MacImageCapture(windows: layers.reversed().map { $0.record })
        guard layers.count > 1 else {
            return MacScreenShot(bounds: MacAXFrame(window.frame),
                pixelWidth: main.image.width, pixelHeight: main.image.height, cgImage: main.image, capture: capture)
        }
        let area = layers.reduce(window.frame) { $0.union($1.frame) }
        let scale = Double(main.image.width) / window.frame.width
        guard let canvas = unsafe CGContext(data: nil, width: Int((area.width * scale).rounded()), height: Int((area.height * scale).rounded()),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: main.image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "The window and what is open over it could not be drawn as one picture.")
        }
        for layer in layers {
            canvas.draw(layer.image, in: CGRect(x: (layer.frame.minX - area.minX) * scale, y: (area.maxY - layer.frame.maxY) * scale,
                                                width: layer.frame.width * scale, height: layer.frame.height * scale))
        }
        guard let image = canvas.makeImage() else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "The window and what is open over it could not be drawn as one picture.")
        }
        return MacScreenShot(bounds: MacAXFrame(area), pixelWidth: image.width, pixelHeight: image.height, cgImage: image, capture: capture)
    }

    @concurrent public func capture(window requested: MacAXWindowIdentity, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure> {
        guard isScreenRecordingTrusted() else { return .failure(.screenRecordingNotTrusted) }
        guard let number = requested.number else {
            return .failure(.operationFailed("window selection",
                "macOS gives this window no number, so it cannot be told from the app's other windows. No picture was taken."))
        }
        var operation = "SCShareableContent.getExcludingDesktopWindows"
        do {
            try Task.checkCancellation()
            let content: SCShareableContent = try await macScreenCaptureWait(context: context) { receive in
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false, completionHandler: receive)
            }
            try Task.checkCancellation()
            let windows = content.windows.filter { !PersonOnlyWindows.contains(number: Int($0.windowID)) }
            guard let window = windows.first(where: { Int($0.windowID) == number && !$0.frame.isEmpty }) else {
                let missing = PersonOnlyWindows.contains(number: number) ? "That is NativeAgent's own window; mac.look app:\"NativeAgent\" shows it."
                    : "The requested window is not among the app's windows any more (closed or replaced); read the app again for its current window."
                return .failure(.operationFailed("window selection", MacWindowStanding.unpictured(requested, context: context) ?? missing))
            }
            operation = "SCScreenshotManager.captureImage"
            return .success(try await Self.windowImage(window, among: windows, context: context))
        } catch {
            return .failure(.operationFailed(operation, [error.localizedDescription, MacWindowStanding.unpictured(requested, context: context)]
                .compactMap { $0 }.joined(separator: " ")))
        }
    }

    @concurrent public func capture(rect: MacAXFrame?, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure> {
        await capture(rect: rect, of: nil, context: context)
    }

    @concurrent func capture(rect: MacAXFrame?, of owners: Set<Int32>?, showingOwn: Bool = false, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure> {
        guard isScreenRecordingTrusted() else { return .failure(.screenRecordingNotTrusted) }
        let content: SCShareableContent
        do {
            content = try await macScreenCaptureWait(context: context) { receive in
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: !showingOwn, completionHandler: receive)
            }
        } catch {
            return .failure(.operationFailed("SCShareableContent.getExcludingDesktopWindows", error.localizedDescription))
        }
        let wanted = rect
        let displays = content.displays
        guard !displays.isEmpty else { return .failure(.noDisplay) }
        let mainID = CGMainDisplayID()
        let selectedID = MacScreenCaptureDisplaySelection.selectedID(
            displays: displays.map { (id: $0.displayID, bounds: CGDisplayBounds($0.displayID)) },
            requested: wanted,
            mainDisplayID: mainID
        )
        guard let display = displays.first(where: { $0.displayID == selectedID }) else {
            return .failure(.noDisplay)
        }

        let displayBounds = CGDisplayBounds(display.displayID)
        let globalRect: CGRect = {
            guard let wanted, wanted.w > 0, wanted.h > 0 else { return displayBounds }
            return CGRect(x: wanted.x, y: wanted.y, width: wanted.w, height: wanted.h)
                .intersection(displayBounds)
        }()
        guard !globalRect.isNull, globalRect.width >= 1, globalRect.height >= 1 else {
            return .failure(.operationFailed("display region selection", "The requested region does not intersect the selected display."))
        }
        let localRect = CGRect(
            x: globalRect.origin.x - displayBounds.origin.x,
            y: globalRect.origin.y - displayBounds.origin.y,
            width: globalRect.width,
            height: globalRect.height
        )
        let mode = CGDisplayCopyDisplayMode(display.displayID)
        let densityX = (mode?.pixelWidth).map { Double($0) / Double(max(1, display.width)) } ?? 1.0
        let densityY = (mode?.pixelHeight).map { Double($0) / Double(max(1, display.height)) } ?? 1.0
        let density = max(1.0, min(max(densityX, densityY), 4.0))

        let sight = PersonOnlyWindows.sight
        let reserved = content.windows.filter {
            let owner = $0.owningApplication?.processID, number = Int($0.windowID)
            guard PersonOnlyWindows.isOwnProcess(owner) || PersonOnlyWindows.contains(number: number) else { return false }
            return !(showingOwn && sight.shows(number, of: owner))
        }
        let filter: SCContentFilter
        if let owners {
            let kept = Set(reserved.map(\.windowID))
            let own = content.windows.filter { window in
                !kept.contains(window.windowID) && window.owningApplication.map { owners.contains($0.processID) } == true
            }
            guard !own.isEmpty else {
                return .failure(.operationFailed("window selection", "The app shows no window there that can be pictured."))
            }
            filter = SCContentFilter(display: display, including: own)
        } else {
            filter = SCContentFilter(display: display, excludingWindows: reserved)
        }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = localRect
        configuration.width = max(1, Int((localRect.width * density).rounded()))
        configuration.height = max(1, Int((localRect.height * density).rounded()))
        configuration.captureResolution = .best
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA

        let capture = MacImageCapture(windows: SystemMacVisualObstructionProbe.windows().filter {
            owners?.contains($0.ownerPID) ?? !SystemMacVisualObstructionProbe.isSystemChrome(pid: $0.ownerPID)
        }).docking(owners == nil ? MacDockItems.pictured(context: context) : [])
        let image: CGImage
        do {
            image = try await macScreenCaptureWait(context: context) { receive in
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration, completionHandler: receive)
            }
        } catch {
            return .failure(.operationFailed("SCScreenshotManager.captureImage", error.localizedDescription))
        }
        return .success(MacScreenShot(
            bounds: MacAXFrame(
                x: Double(globalRect.origin.x),
                y: Double(globalRect.origin.y),
                w: Double(globalRect.width),
                h: Double(globalRect.height)
            ),
            pixelWidth: image.width,
            pixelHeight: image.height,
            cgImage: image,
            capture: capture
        ))
    }
}


public func defaultMacScreenCaptureSource() -> any MacScreenCaptureSource {
    return SystemMacScreenCaptureSource()
}
