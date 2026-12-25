import Dispatch
import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacControl+FusedView.swift` | Anchor and capture a fused view and publish its exact-window evidence; the picture binds to the inspected window with the app's own pop-ups in front of it; an act whose answer was read twice alike in its window takes none, unless the user's screen preview asks |

extension MacControl {
    func handleView(_ body: [String: JSONValue], context: MacOperationContext) async -> MacControlResult {
        let read = await screenViewStore.read { await self.captureView(body, context: context) }
        let result = read.value
        guard !read.published, case .object(var output) = result.output,
              output["view_current"] == .bool(true) else { return result }
        if result.ok, body["semantic_raw_frame"] == .bool(true) {
            output["view"] = .null
            output["marks"] = .array([])
            output["mark_count"] = .int(0)
            output["view_current"] = .bool(false)
            output["view_note"] = .string(output["image_withheld_reason"] != nil
                ? "The picture was not included. The screen changed while it was read, so its controls were dropped; the text read stands."
                : "A newer frame replaced this one while it was read, so its controls no longer apply; the picture and text are as of when it was taken.")
            return MacControlResult(ok: true, action: result.action, output: .object(output),
                error: nil, durationMs: result.durationMs)
        }
        output["view"] = .null
        output["frame_id"] = .null
        output["image"] = .null
        output["image_capture"] = .null
        output["pixel_coverage"] = .null
        if result.ok {
            output["marks"] = .array([])
            output["mark_count"] = .int(0)
        }
        output["view_current"] = .bool(false)
        output["view_note"] = .string(result.ok
            ? "This capture was superseded or invalidated while in flight. Its image and action marks were discarded; take a fresh view before acting."
            : "This capture failed; structural rows describe only what was read, with no current view. No image was published.")
        return MacControlResult(ok: false, action: result.action, output: .object(output),
            error: result.ok ? "view_capture_superseded" : result.error, durationMs: result.durationMs)
    }
    private func captureView(_ body: [String: JSONValue], context: MacOperationContext) async -> (MacControlResult, MacScreenViewSnapshot?) {
        let started = now()
        let viewStartedNs = DispatchTime.now().uptimeNanoseconds
        var anchorPid: Int32?
        var context = context
        let walked = context.capture?.walked
        if context.capture != nil, walked == nil { context.observationMode = .passive }
        if let refused = anchorView(body, walked: walked, anchorPid: &anchorPid, context: context) { return refused }
        let reply = MacViewReply(started: started, now: now)
        guard !Task.isCancelled else { return reply.cancelledResult() }
        let viewing: MacViewCapture
        switch await readViewWindow(body, walked: walked, anchorPid: anchorPid, viewStartedNs: viewStartedNs, context: context) {
        case .next(let read): viewing = read
        case .done(let result): return result
        }
        if let ended = chooseViewCapture(viewing, body: body, reply: reply, context: context) { return ended }
        if let ended = await captureViewPixels(viewing, reply: reply, context: context) { return ended }
        if let ended = await viewOutput(viewing, body: body, reply: reply, context: context) { return ended }
        if let ended = renderViewImage(viewing, reply: reply) { return ended }
        return await publishView(viewing, reply: reply, context: context)
    }
    private func anchorView(
        _ body: [String: JSONValue], walked: (read: MacAXRead, seam: [String: JSONValue])?, anchorPid: inout Int32?, context: MacOperationContext
    ) -> (MacControlResult, MacScreenViewSnapshot?)? {
        if walked == nil, let requested = body["app"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !requested.isEmpty {
            guard accessibilitySource(context: context).isTrusted() else { return (axUntrustedResult(action: "view"), nil) }
            guard context.capture == nil else { return nil }
            let resolution = MacBackgroundSight.resolve(requested, among: accessibilitySource(context: context).runningApps())
            guard case .matched(let app) = resolution else {
                let code = resolution.failureCode ?? "app_not_running"
                return (MacControlResult(ok: false, action: "view", output: .object([
                    "error": .string(code),
                    "message": .string(MacBackgroundSight.words(for: resolution, requested: requested) ?? code),
                ]), error: code, durationMs: 0), nil)
            }
            anchorPid = app.processIdentifier
        }
        return nil
    }
    func elapsedMilliseconds(from start: UInt64, to end: UInt64) -> Int64 {
        Int64((end &- start) / 1_000_000)
    }
    private func discardUnboundCapture() async -> (MacControlResult, MacScreenViewSnapshot?) {
        return (MacControlResult(ok: false, action: "view", output: .object([
            "view": .null, "image": .null, "view_current": .bool(false),
            "message": .string("The observed window or look generation changed; the pixel supplement was discarded."),
        ]), error: "observation_changed", durationMs: 0), nil)
    }
    private func readViewWindow(
        _ body: [String: JSONValue], walked: (read: MacAXRead, seam: [String: JSONValue])?, anchorPid: Int32?, viewStartedNs: UInt64,
        context: MacOperationContext
    ) async -> MacViewStep<MacViewCapture> {
        let semanticRawFrame = body["semantic_raw_frame"] == .bool(true)
        let semanticFocusVisualSurface = body["semantic_focus_visual_surface"] == .bool(true)
        let scope = MacScreenCaptureScope.focusedWindow
        let limits = Self.axLimits(from: body)
        let maxMarks = body["max_marks"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacScreenViewBuilder.hardMaxMarks
        let maxImageBytes = min(
            body["max_image_bytes"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacScreenViewBuilder.hardMaxImageBytes,
            MacScreenViewBuilder.hardMaxImageBytes
        )
        let accessibilityTrusted = accessibilitySource(context: context).isTrusted()
        let screenTrusted = screenCaptureSource.isScreenRecordingTrusted()
        let axSnapshotStartedNs = DispatchTime.now().uptimeNanoseconds
        let binding = context.capture
        var boundWindow: MacAXWindowIdentity?
        if let binding, walked == nil {
            guard let frame = await lookFrameStore.frame(frameId: binding.frameID, context: context),
                  await lookFrameStore.latestFrameId(context: context) == binding.frameID,
                  now().timeIntervalSince(frame.capturedAt) <= MacLookFrameStore.ttlSeconds,
                  let window = frame.windowIdentity, window == binding.window, window.nativeWindow != nil,
                  window.frame != nil, window.attributeGaps.isEmpty else { return .done(await discardUnboundCapture()) }
            boundWindow = window
        }
        var windowRect: MacAXFrame?
        var app: MacAXAppInfo?
        var windowTitle: String?
        var snapshot: MacAXTreeSnapshot?
        var redactionRoot: MacAXElementRef?
        var windowIdentity: MacAXWindowIdentity?
        var axSelfRefused = false
        if accessibilityTrusted {
            switch walked.map({ MacAnchoredRead.read($0.read) })
                ?? anchoredSnapshot(limits: limits, pid: boundWindow?.pid ?? anchorPid, window: boundWindow, complete: semanticRawFrame, context: context) {
            case .read(let read):
                snapshot = read.snapshot
                redactionRoot = read.root
                windowIdentity = read.windowIdentity
                if let boundWindow {
                    guard let observed = read.windowIdentity, observed.attributeGaps.isEmpty,
                          let root = read.snapshot.nodes.first, root.element == read.root,
                          root.attributes.frame == boundWindow.frame else { return .done(await discardUnboundCapture()) }
                    if boundWindow.index == nil {
                        let attributes = root.attributes
                        guard !attributes.labelUnreadable, attributes.attributeGaps.isEmpty else { return .done(await discardUnboundCapture()) }
                        var identity = MacAXWindowIdentity(pid: observed.pid, index: nil, role: attributes.role, subrole: attributes.subrole,
                            title: attributes.title, frame: attributes.frame, attributeGaps: attributes.attributeGaps)
                        identity.nativeWindow = observed.nativeWindow
                        identity.document = observed.document
                        windowIdentity = identity
                    }
                }
                app = read.app
                windowTitle = read.rootTitle
                windowRect = read.snapshot.nodes.first?.attributes.frame
            case .selfProcess:
                axSelfRefused = true
            case .appGone, .windowGone, .windowDrifted:
                break
            case .rendererUnavailable(let reason):
                return .done((MacControlResult(ok: false, action: "view", output: .object([
                    "message": .string(reason), "image": .null,
                ]), error: "renderer_accessibility_unavailable", durationMs: 0), nil))
            }
        }
        guard anchorPid == nil || (windowRect != nil && windowIdentity != nil) else {
            return .done((MacControlResult(ok: false, action: "view", output: .object([
                "error": .string("named_window_unavailable"),
                "message": .string("The named app has no readable window frame; no desktop image was substituted."),
            ]), error: "named_window_unavailable", durationMs: 0), nil))
        }
        if let binding {
            guard let expected = await lookFrameStore.frame(frameId: binding.frameID, context: context),
                  let identity = expected.windowIdentity, identity == windowIdentity,
                  now().timeIntervalSince(expected.capturedAt) <= MacLookFrameStore.ttlSeconds else {
                return .done(await discardUnboundCapture())
            }
        }
        let isolatedWindow = anchorPid != nil || binding != nil
        let transientMenus = isolatedWindow ? [] : app.map {
            MacTransientMenus.read(source: accessibilitySource(context: context), pid: $0.processIdentifier, context: context)
        } ?? []
        let axSnapshotFinishedNs = DispatchTime.now().uptimeNanoseconds
        return .next(MacViewCapture(viewStartedNs: viewStartedNs, semanticRawFrame: semanticRawFrame,
            semanticFocusVisualSurface: semanticFocusVisualSurface, scope: scope, limits: limits, maxMarks: maxMarks, maxImageBytes: maxImageBytes,
            accessibilityTrusted: accessibilityTrusted, screenTrusted: screenTrusted, axSnapshotStartedNs: axSnapshotStartedNs, binding: binding,
            windowRect: windowRect, app: app, windowTitle: windowTitle, snapshot: snapshot, redactionRoot: redactionRoot,
            windowIdentity: windowIdentity, axSelfRefused: axSelfRefused, isolatedWindow: isolatedWindow, transientMenus: transientMenus,
            axSnapshotFinishedNs: axSnapshotFinishedNs))
    }
    private func chooseViewCapture(
        _ viewing: MacViewCapture, body: [String: JSONValue], reply: MacViewReply, context: MacOperationContext
    ) -> (MacControlResult, MacScreenViewSnapshot?)? {
        let semanticRawFrame = viewing.semanticRawFrame
        let semanticFocusVisualSurface = viewing.semanticFocusVisualSurface
        let accessibilityTrusted = viewing.accessibilityTrusted
        let windowRect = viewing.windowRect
        let app = viewing.app
        let snapshot = viewing.snapshot
        guard !Task.isCancelled else { return reply.cancelledResult() }
        let captureRect = windowRect
        let axGeometry: MacScreenViewGeometry? = {
            guard let rect = captureRect ?? windowRect,
                  rect.x.isFinite, rect.y.isFinite, rect.w > 0, rect.h > 0,
                  let width = Int(exactly: rect.w.rounded()), width > 0,
                  let height = Int(exactly: rect.h.rounded()), height > 0 else { return nil }
            return MacScreenViewGeometry(
                bounds: rect,
                pixelWidth: width,
                pixelHeight: height
            )
        }()
        viewing.sceneSelectionStartedNs = DispatchTime.now().uptimeNanoseconds
        viewing.sceneSelectionFinishedNs = viewing.sceneSelectionStartedNs
        var thinReason: String?
        var recognizesPixels = false
        var visualSurfaces: [MacAXFrame] = []
        var pictured = true
        if semanticRawFrame {
            selectScene(viewing, in: axGeometry, body: body, context: context)
            let words = (snapshot?.nodes ?? []).filter { MacPerceptionCompiler.readoutRoles.contains($0.attributes.role) }
                .compactMap { $0.attributes.title ?? $0.attributes.value }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if semanticFocusVisualSurface, let snapshot, let axGeometry {
                visualSurfaces = MacScreenViewBuilder.visualSurfaces(nodes: snapshot.nodes, geometry: axGeometry)
            }
            let canvas = visualSurfaces.first ?? axGeometry.flatMap { geometry in
                viewing.selection.marks.filter { MacScreenViewBuilder.visualSurfaceRoles.contains($0.role) }
                    .compactMap { MacScreenViewBuilder.clipped($0.frame, to: geometry) }
                    .max { $0.w * $0.h < $1.w * $1.h }
            }
            let windowArea = axGeometry.map { $0.bounds.w * $0.bounds.h } ?? 0
            let canvasFraction = canvas.flatMap { windowArea > 0 ? min(1, $0.w * $0.h / windowArea) : nil }
            let chromium: Bool
            do { chromium = try MacChromiumAccessibility.looksChromium(bundleId: app?.bundleIdentifier, pid: app?.processIdentifier) }
            catch {
                return (MacControlResult(ok: false, action: "view",
                    output: .object(["message": .string(error.localizedDescription), "view_current": .bool(false)]),
                    error: "renderer_classification_unavailable", durationMs: 0), nil)
            }
            thinReason = chromium
                || snapshot?.truncated == true ? nil : MacScreenViewBuilder.thinAccessibilityReason(
                    accessibilityTrusted: accessibilityTrusted, marks: viewing.marks, texts: viewing.texts, windowArea: windowArea,
                    canvasFraction: canvasFraction,
                    sourceTextCount: words.count, sourceTextCharacters: words.reduce(0) { $0 + $1.count })
            recognizesPixels = thinReason != nil
                && (!accessibilityTrusted || viewing.selection.marks.count <= 6 || (canvasFraction ?? 0) >= 0.03)
            pictured = body["pixels"] == .string("always") || recognizesPixels
                || thinReason != nil && body["pixels"] == .string("thin")
            viewing.optionalPicture = context.observingActResult || context.opportunisticActPixels && !pictured
            pictured = pictured || context.opportunisticActPixels && context.capture?.answerRead != true && viewing.screenTrusted
            viewing.describedWords = axGeometry.map {
                MacScreenViewBuilder.describedWords(in: visualSurfaces, nodes: snapshot?.nodes ?? [], geometry: $0)
            } ?? []
        }
        let recognizesText = semanticRawFrame && app?.bundleIdentifier != nil
            && context.appCapture != nil
        guard !Task.isCancelled else { return reply.cancelledResult() }
        viewing.axGeometry = axGeometry
        viewing.thinReason = thinReason
        viewing.recognizesPixels = recognizesPixels
        viewing.visualSurfaces = visualSurfaces
        viewing.pictured = pictured
        viewing.recognizesText = recognizesText
        return nil
    }
    func selectScene(_ viewing: MacViewCapture, in geometry: MacScreenViewGeometry?, body: [String: JSONValue], context: MacOperationContext) {
        let snapshot = viewing.snapshot
        let maxMarks = viewing.maxMarks
        let limits = viewing.limits
        viewing.sceneSelectionStartedNs = DispatchTime.now().uptimeNanoseconds
        defer { viewing.sceneSelectionFinishedNs = DispatchTime.now().uptimeNanoseconds }
        guard let snapshot, let geometry else { return }
        let captions = MacScreenViewTextRedaction.nodeSecretContext(snapshot.nodes)
        viewing.selection = MacScreenViewBuilder.select(
            nodes: snapshot.nodes,
            geometry: geometry,
            context: captions,
            maxMarks: maxMarks,
            settableAttributes: { node in
                node.element.map { accessibilitySource(context: context).settableAttributes(of: $0, context: context) } ?? []
            }
        )
        viewing.text = MacScreenViewBuilder.visibleText(
            nodes: snapshot.nodes,
            geometry: geometry,
            context: captions,
            limit: body["max_text_items"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacScreenViewBuilder.hardMaxTextItems
        )
        viewing.marks = viewing.selection.marks.map { $0.toJSON(valueChars: limits.valueChars) }
        viewing.texts = viewing.text.items.map { $0.toJSON(valueChars: limits.valueChars) }
    }
    private func captureViewPixels(_ viewing: MacViewCapture, reply: MacViewReply, context: MacOperationContext) async -> (MacControlResult, MacScreenViewSnapshot?)? {
        let accessibilityTrusted = viewing.accessibilityTrusted
        let app = viewing.app
        let windowIdentity = viewing.windowIdentity
        let redactionRoot = viewing.redactionRoot
        let windowRect = viewing.windowRect
        let pictured = viewing.pictured
        let recognizesText = viewing.recognizesText
        let disclosureDeadline = min(now().addingTimeInterval(MacAXLimits.readSeconds), context.wallDate ?? .distantFuture)
        var redactionNodes: [MacAXNode] = []
        var postRedactionNodes: [MacAXNode] = []
        var imageTargets: [MacImageCapture.PointTarget] = []
        func inspectPixelOwner() throws -> [MacAXNode] {
            try context.holding(\.readDeadline, disclosureDeadline) { context in
                try MacAccessibilityReader.withReadBudget(context: context) { context in
                    guard accessibilityTrusted, let app, let windowIdentity, let redactionRoot,
                          accessibilitySource(context: context).appInfo(pid: app.processIdentifier) == app else {
                        throw SenseFailure(code: "redaction_coverage_unavailable", message: "The pixel owner is unavailable.")
                    }
                    let nodes = try MacScreenViewTextRedaction.inspectSecretFields(source: accessibilitySource(context: context),
                        root: redactionRoot, deadline: disclosureDeadline, context: context)
                    guard let root = nodes.first, root.attributes.role == windowIdentity.role,
                          MacAXWindowIdentity.rectsMatch(root.attributes.frame, windowRect) else {
                        throw SenseFailure(code: "redaction_coverage_unavailable", message: "The observed window identity or geometry changed.")
                    }
                    return nodes
                }
            }
        }
        var coverageFailure: String?
        if !context.seesAsPerson, pictured || recognizesText {
            do { redactionNodes = try inspectPixelOwner() }
            catch { coverageFailure = (error as? SenseFailure)?.message ?? error.localizedDescription }
        }
        let capturedAt = now()
        let screenCaptureStartedNs = DispatchTime.now().uptimeNanoseconds
        var shot: MacScreenShot?
        var imageFailure: MacScreenCaptureFailure?
        if pictured || recognizesText, coverageFailure == nil {
            if let windowIdentity {
                let capture = await screenCaptureSource.capture(window: windowIdentity, context: context)
                switch capture {
                case .success(let value): shot = value
                case .failure(let failure): imageFailure = failure
                }
            } else {
                coverageFailure = "No anchored window is available for capture."
            }
        }
        guard !Task.isCancelled else { return reply.cancelledResult() }
        if pictured || recognizesText, coverageFailure == nil, let shot {
            do {
                if pictured || !context.seesAsPerson {
                    do { postRedactionNodes = try inspectPixelOwner() }
                    catch { guard context.seesAsPerson else { throw error } }
                }
                guard context.seesAsPerson || now() < disclosureDeadline,
                  let provenance = shot.capture, provenance.capturedAt >= capturedAt,
                  provenance.capturedAt <= now(), let windowRect,
                  let capturedWindow = provenance.inspected(number: windowIdentity?.number, frame: windowRect) else {
                    throw SenseFailure(code: "redaction_coverage_unavailable",
                        message: "The capture cannot be bound to the inspected window and lifetime.")
                }
                if pictured { imageTargets = MacImageCapture.pointTargets(nodes: postRedactionNodes,
                    pid: capturedWindow.pid, window: windowIdentity, deadline: disclosureDeadline, source: accessibilityActSource(context: context), context: context) }
            } catch {
                coverageFailure = (error as? SenseFailure)?.message ?? error.localizedDescription
            }
        }
        let screenCaptureFinishedNs = DispatchTime.now().uptimeNanoseconds
        viewing.disclosureDeadline = context.seesAsPerson ? .distantFuture : disclosureDeadline
        viewing.redactionNodes = redactionNodes
        viewing.postRedactionNodes = postRedactionNodes
        viewing.imageTargets = imageTargets
        viewing.coverageFailure = coverageFailure
        viewing.capturedAt = capturedAt
        viewing.screenCaptureStartedNs = screenCaptureStartedNs
        viewing.shot = shot
        viewing.imageFailure = imageFailure
        viewing.screenCaptureFinishedNs = screenCaptureFinishedNs
        return nil
    }

    private func sightedWindowIsCurrent(_ window: MacAXWindowIdentity, root: MacAXElementRef,
                                        context: MacOperationContext) async -> Bool {
        guard let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
              let element = source.element(root), let native = window.nativeWindow,
              native == MacAXNativeElementIdentity(element: element), let frame = window.frame else { return false }
        do {
            return try await MacAccessibilityReader.read(context: context) { context in
                let element = native.element
                var pid: pid_t = 0
                guard AXUIElementGetPid(element, &pid) == .success, pid == window.pid,
                      try MacAXAttributeRead.checkedText(element, kAXRoleAttribute, context: context) == window.role else { return false }
                return try MacAXAttributeRead.checkedFrame(element, context: context) == frame
                    && window.holds(MacAXWindowIdentity.readDocument(element, context: context))
            }
        } catch { return false }
    }

    private func publishView(_ viewing: MacViewCapture, reply: MacViewReply,
                             context: MacOperationContext) async -> (MacControlResult, MacScreenViewSnapshot?) {
        let started = reply.started
        let viewStartedNs = viewing.viewStartedNs
        let capturedAt = viewing.capturedAt
        let scope = viewing.scope
        let geometry = viewing.geometry
        let app = viewing.app
        let windowTitle = viewing.windowTitle
        let selection = viewing.selection
        let windowIdentity = viewing.windowIdentity
        let binding = viewing.binding
        let pictured = viewing.pictured
        let shot = viewing.shot
        let disclosureDeadline = viewing.disclosureDeadline
        let recognizesText = viewing.recognizesText
        let recognizedWindowText = viewing.recognizedWindowText
        let windowTextFailure = viewing.windowTextFailure
        let marks = viewing.marks
        let maxMarks = viewing.maxMarks
        let texts = viewing.texts
        let text = viewing.text
        let snapshot = viewing.snapshot
        let transientMenus = viewing.transientMenus
        let sceneSelectionStartedNs = viewing.sceneSelectionStartedNs
        let sceneSelectionFinishedNs = viewing.sceneSelectionFinishedNs
        let imageRenderFinishedNs = viewing.imageRenderFinishedNs
        let accessibilityTrusted = viewing.accessibilityTrusted
        let imageFailure = viewing.imageFailure
        var output = viewing.output
        var coverageFailure = viewing.coverageFailure
        guard !Task.isCancelled else { return reply.cancelledResult() }
        let viewId = UUID().uuidString
        let capturedView = MacScreenViewSnapshot(
            viewId: viewId,
            capturedAt: capturedAt,
            scope: scope,
            bounds: geometry?.bounds ?? MacAXFrame(x: 0, y: 0, w: 0, h: 0),
            appName: app?.name,
            windowTitle: windowTitle,
            marks: selection.marks,
            windowIdentity: windowIdentity
        )
        if let binding {
            guard await lookFrameStore.latestFrameId(context: context) == binding.frameID else {
                return await discardUnboundCapture()
            }
            binding.viewID = viewId
            let frames = lookFrameStore
            let views = screenViewStore
            let clock = now
            let checkWindow = viewing.maskedImage != nil
            let root = viewing.redactionRoot
            let validationContext = context.with(\.axSession, context.axSession ?? binding.axSession(for: ObjectIdentifier(self)))
                .with(\.capture, nil)
            binding.confirm { [frameID = binding.frameID] in
                if checkWindow {
                    guard let windowIdentity, let root,
                          await self.sightedWindowIsCurrent(windowIdentity, root: root, context: validationContext) else {
                        await views.invalidate(viewId: viewId)
                        return false
                    }
                }
                guard await views.snapshot(viewId: viewId) != nil,
                      let frame = await frames.frame(frameId: frameID, context: validationContext) else { return false }
                return clock().timeIntervalSince(frame.capturedAt) <= MacLookFrameStore.ttlSeconds
            }
        }
        guard let app, accessibilitySource(context: context).appInfo(pid: app.processIdentifier) == app else {
            return await discardUnboundCapture()
        }
        if pictured, coverageFailure == nil, shot != nil, now() >= disclosureDeadline {
            coverageFailure = "The disclosure deadline expired before publication."
        }
        if let coverageFailure {
            viewing.maskedImage = nil
            output["image"] = .null
            output["image_capture"] = .null
            output["image_bytes"] = .null
            output["image_downscale"] = .null
            output["recognize_pixels"] = .bool(false)
            output["image_unavailable_reason"] = .string("redaction_coverage_unavailable")
            output["image_withheld_reason"] = .string(coverageFailure)
            output["message"] = .string("Pixels withheld: \(coverageFailure) The text observation retains its reported coverage.")
            output["pixel_coverage"] = .object([
                "status": .string("withheld"), "reason": .string(coverageFailure),
            ])
        }
        if recognizesText, let bundle = app.bundleIdentifier, let retained = context.appCapture {
            let fields: [String: JSONValue] = if coverageFailure == nil, let recognizedWindowText {
                ["recognized_text": recognizedWindowText.rows,
                    "recognized_text_body": .string(recognizedWindowText.text), "window_text_unavailable_reason": .null]
            } else {
                ["recognized_text": .null, "recognized_text_body": .null,
                    "window_text_unavailable_reason": .string(coverageFailure ?? windowTextFailure
                        ?? "The app capture has no proven recognized text.")]
            }
            context.recording { retained.augment(bundleID: bundle, fields: fields) }
        }
        output["view"] = .string(viewId)
        output["frame_id"] = .string(binding?.frameID ?? viewId)
        output["view_current"] = .bool(true)
        output["captured_at"] = .string(NativeTimestampFormat.plainZulu(capturedAt))
        output["captured_at_epoch_seconds"] = .double(capturedAt.timeIntervalSince1970)
        output["view_ttl_seconds"] = .int(Int64(MacLookFrameStore.ttlSeconds))
        output["marks"] = .array(marks)
        output["mark_count"] = .int(Int64(selection.marks.count))
        output["marks_omitted"] = .int(Int64(selection.omitted))
        output["marks_offscreen"] = .int(Int64(selection.offscreen))
        output["max_marks"] = .int(Int64(max(1, min(maxMarks, MacScreenViewBuilder.hardMaxMarks))))
        output["text"] = .array(texts)
        output["text_omitted"] = .int(Int64(text.omitted))
        output["ax_coverage"] = .string(snapshot.map { $0.truncated ? "partial" : "within_bounds" } ?? "unavailable")
        if let snapshot {
            output.merge(snapshot.readGapsJSON(including: transientMenus.flatMap(\.observedNodes),
                source: accessibilitySource(context: context))) { _, gap in gap }
            output["ax_truncated"] = .bool(snapshot.truncated)
            output["ax_truncation_reasons"] = .array(snapshot.truncationReasons.map { .string($0) })
            output["ax_read_failures"] = .array(snapshot.readFailures.map(JSONValue.string))
            output["ax_skipped_at_least"] = .int(Int64(snapshot.skippedAtLeast))
        }
        let hasImage = viewing.maskedImage != nil || output["image"]?.stringValue != nil
        output["truncated"] = .bool(
            selection.truncated
                || text.omitted > 0
                || (snapshot?.truncated ?? false)
                || pictured && !hasImage
        )
        output["partial"] = output["truncated"]
        output["how_to_read"] = .string(
            "`marks` and `text` contain the selected controls and reading-order text. "
            + "Coverage: \(output["truncated"] == .bool(true) ? "partial" : "within the reported bounds"); "
            + "marks_omitted=\(selection.omitted), text_omitted=\(text.omitted), "
            + "ax_skipped_at_least=\(snapshot.map { String($0.skippedAtLeast) } ?? "unknown"). "
            + "Read ax_truncation_reasons for unseen branches; omitted content is unknown. "
            + "The image depicts only the anchored window; open menus are reported structurally. "
            + "A mark with label_source \"none\" has no observed name. "
            + "A label_source of \"unreadable\" means its caption read failed; attribute_gaps names that read. "
            + "attribute_gaps names failed reads: those attributes are unknown, not absent."
        )
        output["how_to_act"] = .string(
            "Act by name with mac.act {verb: \"click\", target: \"<the element's name>\"}; it "
            + "presses the element the app's own way. Coordinates are for the parts of the picture "
            + "with no marks (canvas, game, video). Marks are only valid for THIS view."
        )
        let viewFinishedNs = DispatchTime.now().uptimeNanoseconds
        output["scene_selection_ms"] = .int(elapsedMilliseconds(
            from: sceneSelectionStartedNs, to: sceneSelectionFinishedNs
        ))
        output["post_render_ms"] = .int(elapsedMilliseconds(
            from: imageRenderFinishedNs, to: viewFinishedNs
        ))
        output["view_total_ms"] = .int(elapsedMilliseconds(
            from: viewStartedNs, to: viewFinishedNs
        ))
        let capture = hasImage ? shot?.capture?.recordingTargets(viewing.imageTargets) : nil
        binding?.picture = viewing.maskedImage.map { ($0, capture) }
        if viewing.maskedImage == nil, let capture { output["image_capture"] = capture.json }
        let ok = coverageFailure != nil ? snapshot != nil
            : pictured ? hasImage || viewing.optionalPicture && snapshot != nil : accessibilityTrusted
        return (MacControlResult(
            ok: ok,
            action: "view",
            output: .object(output),
            error: ok ? nil : imageFailure?.rawValue ?? "no_perception_available",
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        ), capturedView)
    }
}

private enum MacViewStep<Value> {
    case next(Value)
    case done((MacControlResult, MacScreenViewSnapshot?))
}

struct MacViewReply {
    let started: Date
    let now: @Sendable () -> Date
    func cancelledResult() -> (MacControlResult, MacScreenViewSnapshot?) {
        (MacControlResult(
            ok: false, action: "view",
            output: .object([
                "view": .null, "view_current": .bool(false), "image": .null,
                "view_note": .string("This screen request was cancelled; no new view was published."),
            ]),
            error: "view_capture_cancelled",
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        ), nil)
    }
}

final class MacViewCapture {
    let viewStartedNs: UInt64
    var maskedImage: CGImage?
    var optionalPicture = false
    let semanticRawFrame: Bool
    let semanticFocusVisualSurface: Bool
    let scope: MacScreenCaptureScope
    let limits: MacAXLimits
    let maxMarks: Int
    let maxImageBytes: Int
    let accessibilityTrusted: Bool
    let screenTrusted: Bool
    let axSnapshotStartedNs: UInt64
    let binding: MacSightCaptureBinding?
    let windowRect: MacAXFrame?
    let app: MacAXAppInfo?
    let windowTitle: String?
    let snapshot: MacAXTreeSnapshot?
    let redactionRoot: MacAXElementRef?
    let windowIdentity: MacAXWindowIdentity?
    let axSelfRefused: Bool
    let isolatedWindow: Bool
    let transientMenus: [MacTransientMenus.Menu]
    let axSnapshotFinishedNs: UInt64
    var axGeometry: MacScreenViewGeometry?
    var sceneSelectionStartedNs: UInt64 = 0
    var sceneSelectionFinishedNs: UInt64 = 0
    var selection = MacScreenViewBuilder.Selection(marks: [], omitted: 0, offscreen: 0)
    var text = MacScreenViewBuilder.TextSelection(items: [], omitted: 0)
    var marks: [JSONValue] = []
    var texts: [JSONValue] = []
    var thinReason: String?
    var recognizesPixels = false
    var visualSurfaces: [MacAXFrame] = []
    var describedWords: [MacAXFrame] = []
    var pictured = true
    var recognizesText = false
    var disclosureDeadline = Date.distantPast
    var redactionNodes: [MacAXNode] = []
    var postRedactionNodes: [MacAXNode] = []
    var imageTargets: [MacImageCapture.PointTarget] = []
    var coverageFailure: String?
    var capturedAt = Date.distantPast
    var screenCaptureStartedNs: UInt64 = 0
    var shot: MacScreenShot?
    var imageFailure: MacScreenCaptureFailure?
    var screenCaptureFinishedNs: UInt64 = 0
    var output: [String: JSONValue] = [:]
    var geometry: MacScreenViewGeometry?
    var secrets: [MacAXFrame] = []
    var recognizedWindowText: (rows: JSONValue, text: String)?
    var windowTextFailure: String?
    var imageRenderFinishedNs: UInt64 = 0

    init(viewStartedNs: UInt64, semanticRawFrame: Bool, semanticFocusVisualSurface: Bool, scope: MacScreenCaptureScope, limits: MacAXLimits,
         maxMarks: Int, maxImageBytes: Int, accessibilityTrusted: Bool, screenTrusted: Bool, axSnapshotStartedNs: UInt64,
         binding: MacSightCaptureBinding?, windowRect: MacAXFrame?, app: MacAXAppInfo?, windowTitle: String?, snapshot: MacAXTreeSnapshot?,
         redactionRoot: MacAXElementRef?, windowIdentity: MacAXWindowIdentity?, axSelfRefused: Bool, isolatedWindow: Bool,
         transientMenus: [MacTransientMenus.Menu], axSnapshotFinishedNs: UInt64) {
        self.viewStartedNs = viewStartedNs
        self.semanticRawFrame = semanticRawFrame
        self.semanticFocusVisualSurface = semanticFocusVisualSurface
        self.scope = scope
        self.limits = limits
        self.maxMarks = maxMarks
        self.maxImageBytes = maxImageBytes
        self.accessibilityTrusted = accessibilityTrusted
        self.screenTrusted = screenTrusted
        self.axSnapshotStartedNs = axSnapshotStartedNs
        self.binding = binding
        self.windowRect = windowRect
        self.app = app
        self.windowTitle = windowTitle
        self.snapshot = snapshot
        self.redactionRoot = redactionRoot
        self.windowIdentity = windowIdentity
        self.axSelfRefused = axSelfRefused
        self.isolatedWindow = isolatedWindow
        self.transientMenus = transientMenus
        self.axSnapshotFinishedNs = axSnapshotFinishedNs
    }
}
