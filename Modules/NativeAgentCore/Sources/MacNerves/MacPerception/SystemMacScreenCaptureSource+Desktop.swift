import Foundation
import NativeAgentCore
// Blueprint: | `SystemMacScreenCaptureSource+Desktop.swift` | `captureDesktop`: the primary screen as the person sees it, taken once its windows hold still (at most 1.5 seconds), without NativeAgent's own windows; the controls of the windows in front that can be read meanwhile are recorded with it, so a point on it is checked as one on a window's picture is |

extension SystemMacScreenCaptureSource {
    @concurrent public func captureDesktop(context: MacOperationContext) async throws -> MacScreenShot {
        var windows = SystemMacVisualObstructionProbe.windows()
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(100))
            let now = SystemMacVisualObstructionProbe.windows()
            if now == windows { break }
            windows = now
        }
        let still = windows
        async let controls = Self.controls(of: still, context: context)
        let shot = try await capture(rect: nil, context: context).get()
        let targets = await controls
        try Task.checkCancellation()
        return MacScreenShot(bounds: shot.bounds, pixelWidth: shot.pixelWidth, pixelHeight: shot.pixelHeight, cgImage: shot.cgImage,
            capture: shot.capture.map { .init(capturedAt: $0.capturedAt, windows: $0.windows, targets: targets, docked: $0.docked) })
    }

    @concurrent private static func controls(of windows: [MacVisualWindowRecord], context: MacOperationContext) async -> [MacImageCapture.PointTarget] {
        let source = defaultMacAXElementSource(), deadline = Date().addingTimeInterval(0.75)
        let context = context.with(\.seesAsPerson, true).with(\.readDeadline, deadline)
        var found: [MacImageCapture.PointTarget] = []
        for window in windows where window.layer == 0 {
            guard Date() < deadline, !Task.isCancelled else { break }
            guard let root = source.windowRoots(pid: window.ownerPID, context: context).first(where: { $0.identity.number == window.number }),
                  let nodes = try? MacScreenViewTextRedaction.inspectSecretFields(source: source, root: root.ref,
                deadline: deadline, context: context) else { continue }
            found += MacImageCapture.pointTargets(nodes: nodes, pid: window.ownerPID,
                window: root.identity.retainingWindow(root.ref, in: source, context: context), deadline: deadline, source: defaultMacAXActSource(),
                context: context).map { target in
                    var target = target
                    target.windowNumber = window.number
                    return target
                }
        }
        return found
    }
}
