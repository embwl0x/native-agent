import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import NativeAgentCore
import NativeAgentShared
import ScreenCaptureKit
// Blueprint: | `SystemMacScreenCaptureSource.swift` | Bounded ScreenCaptureKit capture and callback settlement; a window's picture includes the app's own pop-ups over it (lists, menus), as a person sees it |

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
        guard let pid = window.owningApplication?.processID, !windows.isEmpty else { return [] }
        let near = window.frame.insetBy(dx: -8, dy: -8)
        let order = SystemMacVisualObstructionProbe.windows().map(\.number)
        guard let own = order.firstIndex(of: Int(window.windowID)) else { return [] }
        return windows.filter { other in
            guard other.windowID != window.windowID, other.isOnScreen, other.owningApplication?.processID == pid,
                  other.frame.intersects(near), !PersonOnlyWindows.contains(number: Int(other.windowID)),
                  let index = order.firstIndex(of: Int(other.windowID)), index < own else { return false }
            return other.windowLayer > window.windowLayer || (other.title ?? "").isEmpty
        }
    }

    private static func windowImage(_ window: SCWindow, among windows: [SCWindow], displays: [SCDisplay], maxPixelWidth: Int? = nil,
                                    context: MacOperationContext) async throws -> MacScreenShot {
        try Task.checkCancellation()
        guard let owner = window.owningApplication else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "The window's process identity is unavailable; read the app again.")
        }
        guard !PersonOnlyWindows.isOwnProcess(owner.processID) else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "NativeAgent's own window is for the user only; use page.screenshot.")
        }
        let over = popups(over: window, among: windows)
        if !over.isEmpty, let display = displays.first(where: { $0.frame.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) }) {
            let union = over.reduce(window.frame) { $0.union($1.frame) }.intersection(display.frame)
            let numbers = Set(([window] + over).map { Int($0.windowID) })
            let capture = MacImageCapture(windows: SystemMacVisualObstructionProbe.windows().filter { numbers.contains($0.number) })
            guard !union.isNull, capture.windows.contains(where: { $0.number == Int(window.windowID) && $0.pid == owner.processID
                && MacAXWindowIdentity.rectsMatch($0.frame, MacAXFrame(x: window.frame.minX, y: window.frame.minY,
                    w: window.frame.width, h: window.frame.height)) }) else {
                throw MacScreenCaptureFailure.operationFailed("window capture", "The selected window changed before capture; read it again.")
            }
            let filter = SCContentFilter(display: display, including: [window] + over)
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = CGRect(x: union.minX - display.frame.minX, y: union.minY - display.frame.minY,
                                              width: union.width, height: union.height)
            var scale = max(1, min(Double(filter.pointPixelScale), 4))
            if let maxPixelWidth { scale = min(scale, Double(max(1, maxPixelWidth)) / max(1, union.width)) }
            configuration.width = max(1, Int((union.width * scale).rounded()))
            configuration.height = max(1, Int((union.height * scale).rounded()))
            configuration.showsCursor = false
            configuration.captureResolution = .best
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            let image: CGImage = try await macScreenCaptureWait(context: context) { receive in
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration, completionHandler: receive)
            }
            try Task.checkCancellation()
            return MacScreenShot(bounds: MacAXFrame(x: union.minX, y: union.minY, w: union.width, h: union.height),
                pixelWidth: image.width, pixelHeight: image.height, cgImage: image, capture: capture)
        }
        let capture = MacImageCapture(windows: SystemMacVisualObstructionProbe.windows(including: window.windowID).filter {
            $0.number == Int(window.windowID)
        })
        guard let capturedWindow = capture.windows.first,
              capturedWindow.pid == window.owningApplication?.processID,
              MacAXWindowIdentity.rectsMatch(capturedWindow.frame,
                  MacAXFrame(x: window.frame.minX, y: window.frame.minY,
                             w: window.frame.width, h: window.frame.height)) else {
            throw MacScreenCaptureFailure.operationFailed("window capture", "The selected window changed before capture; read it again.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let rect = filter.contentRect
        var scale = max(1, min(Double(filter.pointPixelScale), 4))
        if let maxPixelWidth { scale = min(scale, Double(max(1, maxPixelWidth)) / max(1, rect.width)) }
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
        return MacScreenShot(bounds: MacAXFrame(
            x: window.frame.minX, y: window.frame.minY, w: window.frame.width, h: window.frame.height),
            pixelWidth: image.width, pixelHeight: image.height, cgImage: image, capture: capture)
    }

    private static func frontmost(of ids: [UInt32], in windows: [SCWindow], titled title: String?) -> UInt32? {
        guard ids.count > 1 else { return nil }
        var held = windows.filter { ids.contains($0.windowID) }
        let keeps: [(SCWindow) -> Bool] = [{ $0.isOnScreen }, { title != nil && $0.title == title }]
        for keep in keeps {
            let narrowed = held.filter(keep)
            if !narrowed.isEmpty { held = narrowed }
        }
        if held.count == 1 { return held[0].windowID }
        let front = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        return front.first { id in held.contains { $0.windowID == id } }
    }

    @concurrent public func capture(window requested: MacAXWindowIdentity, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure> {
        guard isScreenRecordingTrusted() else { return .failure(.screenRecordingNotTrusted) }
        var operation = "SCShareableContent.getExcludingDesktopWindows"
        do {
            try Task.checkCancellation()
            let content: SCShareableContent = try await macScreenCaptureWait(context: context) { receive in
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false, completionHandler: receive)
            }
            try Task.checkCancellation()
            let windows = content.windows.filter { !PersonOnlyWindows.contains(number: Int($0.windowID)) }
            let candidates = windows.compactMap { window -> (id: UInt32, pid: Int32, frame: MacAXFrame)? in
                guard let owner = window.owningApplication else { return nil }
                return (window.windowID, owner.processID, MacAXFrame(
                    x: window.frame.minX, y: window.frame.minY,
                    w: window.frame.width, h: window.frame.height))
            }
            let selected = MacScreenCaptureWindowSelection.selectedID(windows: candidates, requested: requested)
                ?? Self.frontmost(of: MacScreenCaptureWindowSelection.matching(windows: candidates, requested: requested).map(\.id),
                                  in: windows, titled: requested.title)
            guard let selected, let window = windows.first(where: { $0.windowID == selected }) else {
                let count = MacScreenCaptureWindowSelection.matching(windows: candidates, requested: requested).count
                let reserved = content.windows.contains { PersonOnlyWindows.contains(number: Int($0.windowID)) && $0.owningApplication?.processID == requested.pid }
                return .failure(.operationFailed("window selection", count > 1
                    ? "\(count) of the app's on-screen windows have the requested window's frame, so which one to capture is ambiguous; read the app again."
                    : reserved ? "The requested window is reserved for the user and cannot be captured."
                    : "The requested window is not among the app's windows any more (closed or replaced); read the app again for its current window."))
            }
            operation = "SCScreenshotManager.captureImage"
            return .success(try await Self.windowImage(window, among: windows, displays: content.displays, context: context))
        } catch {
            return .failure(.operationFailed(operation, error.localizedDescription))
        }
    }

    @concurrent public func windowCapture(context: MacOperationContext) async -> MacScreenWindowCapture {
        guard isScreenRecordingTrusted() else { return { _, _ in .failure(.screenRecordingNotTrusted) } }
        let content: MacScreenCaptureValue<SCShareableContent>
        do {
            content = MacScreenCaptureValue(value: try await macScreenCaptureWait(context: context) { receive in
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false, completionHandler: receive)
            })
        } catch {
            let failure = MacScreenCaptureFailure.operationFailed("SCShareableContent.getExcludingDesktopWindows", error.localizedDescription)
            return { _, _ in .failure(failure) }
        }
        return { windowNumber, maxPixelWidth in
            do {
                try Task.checkCancellation()
                guard let window = content.value.windows.first(where: { Int($0.windowID) == windowNumber }),
                      !PersonOnlyWindows.contains(number: windowNumber) else {
                    return .failure(.operationFailed("window selection",
                        "The requested window is absent or reserved for the user; read the app again for its current window."))
                }
                return .success(try await Self.windowImage(window, among: [], displays: content.value.displays,
                                                           maxPixelWidth: maxPixelWidth, context: context))
            } catch {
                return .failure(.operationFailed("SCScreenshotManager.captureImage", error.localizedDescription))
            }
        }
    }

    @concurrent public func capture(rect: MacAXFrame?, context: MacOperationContext) async -> Result<MacScreenShot, MacScreenCaptureFailure> {
        guard isScreenRecordingTrusted() else { return .failure(.screenRecordingNotTrusted) }
        let content: SCShareableContent
        do {
            content = try await macScreenCaptureWait(context: context) { receive in
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true, completionHandler: receive)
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

        let filter = SCContentFilter(
            display: display,
            excludingWindows: content.windows.filter {
                PersonOnlyWindows.isOwnProcess($0.owningApplication?.processID) || PersonOnlyWindows.contains(number: Int($0.windowID))
            }
        )
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = localRect
        configuration.width = max(1, Int((localRect.width * density).rounded()))
        configuration.height = max(1, Int((localRect.height * density).rounded()))
        configuration.captureResolution = .best
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA

        let capture = MacImageCapture(windows: SystemMacVisualObstructionProbe.windows()).docking(MacDockItems.read(context: context))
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
