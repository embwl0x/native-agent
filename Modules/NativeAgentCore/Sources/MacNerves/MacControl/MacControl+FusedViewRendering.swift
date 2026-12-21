import AppKit
import Dispatch
import Foundation
import CoreGraphics
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacControl+FusedViewRendering.swift` | Fuse image masks, retained text and encoded screen output |

extension MacControl {
    func viewOutput(
        _ viewing: MacViewCapture, body: [String: JSONValue], reply: MacViewReply, context: MacOperationContext
    ) async -> (MacControlResult, MacScreenViewSnapshot?)? {
        let isolatedWindow = viewing.isolatedWindow
        let capturedAt = viewing.capturedAt
        let accessibilityTrusted = viewing.accessibilityTrusted
        let screenTrusted = viewing.screenTrusted
        let scope = viewing.scope
        let app = viewing.app
        let transientMenus = viewing.transientMenus
        let windowTitle = viewing.windowTitle
        let limits = viewing.limits
        let axSnapshotStartedNs = viewing.axSnapshotStartedNs
        let axSnapshotFinishedNs = viewing.axSnapshotFinishedNs
        let screenCaptureStartedNs = viewing.screenCaptureStartedNs
        let screenCaptureFinishedNs = viewing.screenCaptureFinishedNs
        let thinReason = viewing.thinReason
        let recognizesPixels = viewing.recognizesPixels
        let axSelfRefused = viewing.axSelfRefused
        let shot = viewing.shot
        let axGeometry = viewing.axGeometry
        let semanticRawFrame = viewing.semanticRawFrame
        let pictured = viewing.pictured
        let recognizesText = viewing.recognizesText
        let redactionNodes = viewing.redactionNodes
        let postRedactionNodes = viewing.postRedactionNodes
        let disclosureDeadline = viewing.disclosureDeadline
        var coverageFailure = viewing.coverageFailure
        let observedPointer = isolatedWindow ? nil : pointerPositionSource.currentPosition()
        let fusionGapMs = Int(abs(now().timeIntervalSince(capturedAt)) * 1000)
        var output: [String: JSONValue] = [
            "accessibility_trusted": .bool(accessibilityTrusted),
            "screen_recording_trusted": .bool(screenTrusted),
            "scope": .string(scope.rawValue),
            "capture_isolated_window": .bool(true),
            "app": app?.toJSON() ?? .null,
            "transient_menus": MacTransientMenus.json(transientMenus),
            "pointer": observedPointer?.json ?? .null,
            "window_title": windowTitle.map {
                MacScreenViewTextRedaction.redactedLegendString(
                    $0,
                    valueChars: limits.valueChars
                )
            } ?? .null,
            "fusion_gap_ms": .int(Int64(fusionGapMs)),
            "ax_snapshot_ms": .int(elapsedMilliseconds(
                from: axSnapshotStartedNs, to: axSnapshotFinishedNs
            )),
            "screen_capture_ms": .int(elapsedMilliseconds(
                from: screenCaptureStartedNs, to: screenCaptureFinishedNs
            )),
        ]
        output["thin_accessibility_reason"] = thinReason.map(JSONValue.string)
        if recognizesPixels { output["recognize_pixels"] = .bool(true) }
        if !accessibilityTrusted {
            output["accessibility_note"] = .string(MacAccessibilityReader.notTrustedNote)
        }
        if axSelfRefused {
            output["accessibility_note"] = .string(Self.selfInspectionNote)
        }
        if !screenTrusted {
            output["screen_recording_note"] = .string(Self.screenRecordingNote)
        }
        let geometry = shot.map { MacScreenViewGeometry(shot: $0) } ?? axGeometry
        if !semanticRawFrame { selectScene(viewing, in: geometry, body: body, context: context) }
        guard !Task.isCancelled else { return reply.cancelledResult() }
        var secrets: [MacAXFrame] = []
        if pictured || recognizesText, coverageFailure == nil, let shot {
            let renderGeometry = MacScreenViewGeometry(shot: shot)
            if let beforeMasks = MacScreenViewTextRedaction.secretFrames(
                nodes: redactionNodes, geometry: renderGeometry, deadline: disclosureDeadline, context: context),
               let afterMasks = MacScreenViewTextRedaction.secretFrames(
                nodes: postRedactionNodes, geometry: renderGeometry, deadline: disclosureDeadline, context: context) {
                secrets = beforeMasks + afterMasks.filter { !beforeMasks.contains($0) }
            } else {
                coverageFailure = "Secret mask compilation exceeded its deadline."
            }
        }
        var recognizedWindowText: (rows: JSONValue, text: String)?
        var windowTextFailure: String?
        if recognizesText {
            do {
                if let coverageFailure {
                    throw SenseFailure(code: "redaction_coverage_unavailable", message: coverageFailure)
                }
                guard let shot else {
                    throw SenseFailure(code: "source_unavailable", message: "The app read has no window capture for redacted text recognition.")
                }
                recognizedWindowText = try await MacAppWindowText.readCaptured(shot, excluding: secrets)
            } catch {
                windowTextFailure = (error as? SenseFailure)?.message ?? error.localizedDescription
            }
            guard !Task.isCancelled else { return reply.cancelledResult() }
        }
        viewing.output = output
        viewing.geometry = geometry
        viewing.secrets = secrets
        viewing.coverageFailure = coverageFailure
        viewing.recognizedWindowText = recognizedWindowText
        viewing.windowTextFailure = windowTextFailure
        return nil
    }
    func renderViewImage(_ viewing: MacViewCapture, reply: MacViewReply) -> (MacControlResult, MacScreenViewSnapshot?)? {
        let pictured = viewing.pictured
        let shot = viewing.shot
        let semanticRawFrame = viewing.semanticRawFrame
        let selection = viewing.selection
        let secrets = viewing.secrets
        let maxImageBytes = viewing.maxImageBytes
        let disclosureDeadline = viewing.disclosureDeadline
        let redactionNodes = viewing.redactionNodes
        let postRedactionNodes = viewing.postRedactionNodes
        let imageTargets = viewing.imageTargets
        let semanticFocusFrame = viewing.semanticFocusFrame
        let surfaceUndescribed = viewing.surfaceUndescribed
        let app = viewing.app
        let geometry = viewing.geometry
        var output = viewing.output
        var imageFailure = viewing.imageFailure
        var coverageFailure = viewing.coverageFailure
        var imageDownscale: Double?
        var imageBytes: Int?
        let imageRenderStartedNs = DispatchTime.now().uptimeNanoseconds
        if pictured, coverageFailure == nil, let shot {
            do {
                let renderGeometry = MacScreenViewGeometry(shot: shot)
                let placements = semanticRawFrame
                    ? []
                    : selection.marks.compactMap {
                        renderGeometry.placement(mark: $0.mark, frame: $0.frame)
                    }
                let encode: (Double) -> Data? = { rung in
                    guard !Task.isCancelled else { return nil }
                    return self.screenImageRenderer.renderPNG(shot: shot, placements: placements, secretFrames: secrets, downscale: rung)
                }
                let bound = semanticRawFrame && viewing.binding != nil
                let image = bound
                    ? screenImageRenderer.renderImage(shot: shot, placements: placements, secretFrames: secrets, downscale: 1)
                    : nil
                let fitted = bound ? nil : semanticRawFrame
                    ? encode(1).map { (data: $0, downscale: 1.0) }
                    : MacScreenViewBuilder.fitImage(maxBytes: maxImageBytes, encode: encode)
                guard !Task.isCancelled else { return reply.cancelledResult() }
                if image != nil || fitted != nil {
                    guard now() < disclosureDeadline else {
                        throw SenseFailure(code: "redaction_coverage_unavailable", message: "The disclosure deadline expired before image release.")
                    }
                    output["pixel_coverage"] = .object([
                        "status": .string("complete"),
                        "before_nodes": .int(Int64(redactionNodes.count)),
                        "after_nodes": .int(Int64(postRedactionNodes.count)),
                        "masked_regions": .int(Int64(secrets.count)),
                    ])
                    viewing.maskedImage = image
                    output["image"] = fitted.map { .string($0.data.base64EncodedString()) }
                    output["image_capture"] = shot.capture?.recordingTargets(imageTargets).json
                    output["image_format"] = fitted.map { _ in .string("png") }
                    output["image_annotations"] = .bool(!semanticRawFrame)
                    imageDownscale = image != nil ? 1 : fitted?.downscale
                    imageBytes = fitted?.data.count
                    output["image_origin"] = .object([
                        "x": .double(renderGeometry.bounds.x),
                        "y": .double(renderGeometry.bounds.y),
                    ])
                    output["image_logical_size"] = .object([
                        "w": .double(renderGeometry.bounds.w),
                        "h": .double(renderGeometry.bounds.h),
                    ])
                    output["image_pixel_size"] = .object([
                        "w": .int(Int64(renderGeometry.pixelWidth)),
                        "h": .int(Int64(renderGeometry.pixelHeight)),
                    ])
                    output["semantic_focus_frame"] = semanticFocusFrame.map { frame in
                        .object([
                            "x": .double(frame.x), "y": .double(frame.y),
                            "w": .double(frame.w), "h": .double(frame.h),
                        ])
                    } ?? .null
                    if surfaceUndescribed { output["semantic_focus_undescribed"] = .bool(true) }
                } else {
                    imageFailure = semanticRawFrame ? .encodeFailed : .exceedsByteCap
                }
            } catch {
                coverageFailure = (error as? SenseFailure)?.message ?? error.localizedDescription
            }
        }
        let imageRenderFinishedNs = DispatchTime.now().uptimeNanoseconds
        output["image_render_ms"] = .int(elapsedMilliseconds(
            from: imageRenderStartedNs, to: imageRenderFinishedNs
        ))
        if output["image"] == nil {
            output["image"] = .null
            if pictured, viewing.maskedImage == nil, coverageFailure == nil {
                let failure = imageFailure ?? .captureFailed
                output["image_unavailable_reason"] = .string(failure.rawValue)
                output["message"] = .string(failure.localizedDescription)
                output["remedy"] = failure.remedy(app: app?.bundleIdentifier)
            }
        }
        output["image_bytes"] = imageBytes.map { .int(Int64($0)) } ?? .null
        output["image_downscale"] = imageDownscale.map { .double($0) } ?? .null
        output["max_image_bytes"] = .int(Int64(maxImageBytes))
        if let geometry {
            output["logical_size"] = .object([
                "w": .double(geometry.bounds.w),
                "h": .double(geometry.bounds.h),
            ])
            output["origin"] = .object([
                "x": .double(geometry.bounds.x),
                "y": .double(geometry.bounds.y),
            ])
            output["scale"] = .double(geometry.reportedScale)
            if output["image_pixel_size"] == nil {
                output["image_pixel_size"] = .object([
                    "w": .int(Int64(geometry.pixelWidth)),
                    "h": .int(Int64(geometry.pixelHeight)),
                ])
            }
        }
        viewing.output = output
        viewing.imageFailure = imageFailure
        viewing.coverageFailure = coverageFailure
        viewing.imageRenderFinishedNs = imageRenderFinishedNs
        return nil
    }
}
