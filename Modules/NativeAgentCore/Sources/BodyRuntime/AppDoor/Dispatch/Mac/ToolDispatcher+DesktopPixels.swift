import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import Darwin
import NativeAgentShared
import CoreGraphics
import SenseCore
// Blueprint: | `ToolDispatcher+DesktopPixels.swift` | `ToolDispatcher`, `desktopPixelsRequested` (an app, part or window asks for that window, not the desktop), `desktopPixels`; masked capture, where a window drawn shrunken (a Mission Control thumbnail) shows when the picture holds under 0.3 pixels per point of its content, too few to read, or when none of its app's windows of that shape holds a secret field; settled saves |

extension ToolDispatcher {
    func impl_mac_screenshot_save(turn: Turn, invocation: ChatToolInvocation, input: MacScreenshotSaveArgs, surface: String) async throws -> JSONValue {
        func invalid(_ code: String, _ detail: String, field: String, accepted: String) -> ToolFailureError {
            ToolFailureError(detail, argumentPath: "args.\(field)", accepted: accepted, effects: .none,
                nextCall: ToolFailureError.call("app", ["find": .string("mac.screenshot_save")]),
                code: code, status: .refused, instruction: "Correct args.\(field); inspect mac.screenshot_save for the accepted call.",
                    recovery: .correctArguments)
        }
        let access = try await fullMacToolAccess(turn: turn, surface: surface)
        guard access.fileOpsAllowed, access.accessibilityAllowed else {
            if let need = macControlCategoryNeedEnvelope(invocation: invocation,
                categories: ["accessibility", "file_ops"], mode: .write,
                why: "Screen control and file access let me save a screenshot on your Mac."
            ) { return need }
            throw ToolFailureError("Saving screenshots requires Full Mac file access and Accessibility.", effects: .none,
                owner: "Full Mac access", tap: "NativeAgent > Trust > Full Mac", personDecides: true,
                code: "screenshot_access_denied", status: .refused,
                instruction: "Ask the user to review Full Mac file access and Accessibility in Trust.")
        }
        guard defaultMacScreenCaptureSource().isScreenRecordingTrusted() else {
            return .object(["status": .string("refused"), "effects": .string("none"),
                "reason": .string("screen_recording_not_trusted"),
                "detail": .string("Screen Recording permission is required to save a screenshot."),
                "remedy": SystemPermissionPreflight.remedy("screen_recording") ?? .null])
        }
        let selectors = [input.windowId != nil, input.app != nil, input.region != nil].filter { $0 }
        guard selectors.count <= 1 else {
            throw invalid("conflicting_capture_selectors", "Choose only one of window_id, app or region.", field: "window_id|app|region",
                accepted: "at most one selector")
        }
        var args = ["-x", "-t", "png"]
        if let window = input.windowId {
            guard case .int(let id) = window, id > 0, id <= Int64(UInt32.max) else {
                throw invalid("invalid_window_id", "window_id must be a positive window number.", field: "window_id", accepted: "integer 1...4294967295")
            }
            args += ["-l", String(id)]
        } else if let app = input.app {
            guard app.trimmedNonEmpty != nil else {
                throw invalid("invalid_capture_app", "app must name a visible app.", field: "app", accepted: "one visible app name")
            }
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let matches = windows.filter {
                ($0[kCGWindowOwnerName as String] as? String)?.caseInsensitiveCompare(app) == .orderedSame
                    && ($0[kCGWindowLayer as String] as? Int) == 0
            }
            guard Set(matches.compactMap { $0[kCGWindowOwnerPID as String] as? Int }).count == 1,
                  let id = matches.first?[kCGWindowNumber as String] as? Int else {
                throw invalid("capture_app_not_unique", "No unique visible app named '\(app)'; supply window_id for an exact window.",
                    field: "app", accepted: "one visible app, or an exact window_id instead")
            }
            args += ["-l", String(id)]
        } else if let region = input.region {
            let parts = region.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let values = parts.compactMap(Int.init)
            guard parts.count == 4, values.count == 4, values[2] > 0, values[3] > 0 else {
                throw invalid("invalid_capture_region", "region must be x,y,width,height in screen points with positive width and height.",
                    field: "region", accepted: "x,y,width,height; integer screen points; width and height > 0")
            }
            args += ["-R", values.map(String.init).joined(separator: ",")]
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let requested = input.path.flatMap { $0.trimmedNonEmpty == nil ? nil : $0 } ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/Screenshot \(formatter.string(from: Date())).png").path
        let path = URL(fileURLWithPath: NativeAgentWorkspaceRoot.fileSpelling(requested)).standardizedFileURL.resolvingSymlinksInPath()
        guard path.pathExtension.lowercased() == "png", !connectorPathIsSensitiveData(path, dataRoot: dataRoot, turn: turn) else {
            throw invalid("capture_path_denied", "Choose a PNG path outside sensitive app data.", field: "path",
                accepted: "PNG path outside protected app data")
        }
        var paths = [path]
        if selectors.isEmpty {
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
                throw ToolFailureError("The active display list was empty or unreadable.", effects: .none,
                    tap: "Mac > display connection", personDecides: true, code: "active_displays_unavailable",
                    instruction: "Ask the user to connect or wake a display before saving a screenshot.")
            }
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
                throw ToolFailureError("The active display list could not be read.", effects: .none,
                    tap: "Mac > display connection", personDecides: true, code: "active_displays_unavailable",
                    instruction: "Ask the user to check the display connection before saving a screenshot.")
            }
            let screens = displays.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.count
            for screen in 1..<max(1, screens) {
                paths.append(path.deletingPathExtension().appendingPathExtension("\(screen + 1).png"))
            }
        }
        guard paths.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) else {
            throw invalid("capture_path_exists", "A screenshot path already exists; choose another path.", field: "path",
                accepted: "unused PNG path, including numbered paths for additional displays")
        }
        try Task.checkCancellation()
        let process = ManagedProcess()
        process.life = turn.enclosingCall
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = args + paths.map(\.path)
        process.standardInput = FileHandle.nullDevice
        let capture = try InvokeOutputCapture(process: process, stderrCap: 8 * 1024)
        return await SubprocessWork(process).run { [paths] exit -> JSONValue in
            let output = capture.finish()
            let saved = paths.filter { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 }
            let complete = exit.launched && exit.code == 0 && saved.count == paths.count
            let detail: String
            if let failure = exit.terminationError {
                detail = failure
            } else if let launchError = exit.launchError {
                detail = "screencapture could not start: \(launchError)"
            } else if exit.stopped {
                detail = "Screenshot save stopped; observed \(saved.count) of \(paths.count) saved files."
            } else if complete {
                detail = "System screenshot saved; pixels were not delivered to the model."
            } else {
                detail = "screencapture exited \(exit.code): \(output.stderr); saved \(saved.count) of \(paths.count) files."
            }
            var result: [String: JSONValue] = ["status": .string(exit.stopped ? "stopped" : complete ? "saved" : "failed"),
                "path": .string(path.path), "paths": .array(saved.map { .string($0.path) }), "ran": .bool(exit.launched),
                "effects": .string(!exit.launched ? "none" : complete ? "occurred" : saved.isEmpty ? "unknown" : "partial"),
                "detail": .string(detail), "image_pixels": .bool(false)]
            if exit.stopped || !complete {
                result["reason"] = .string(exit.stopped ? "screenshot_save_stopped"
                    : exit.launchError != nil ? "screenshot_process_launch_failed" : "screenshot_save_incomplete")
                result["remedy"] = Repair.reconcile(
                    instruction: "Inspect the destination directory and retained paths before another save; files may already exist.",
                    nextCall: .object(["tool": .string("app"), "input": .object([
                        "action": .string("files.list"), "args": .object(["path": .string(path.deletingLastPathComponent().path)]),
                    ])]))
            }
            return .object(result)
        }
    }

    static func desktopPixelsRequested(_ input: [String: JSONValue]) throws -> Bool {
        guard let value = input["pixels"], value != .null else { return false }
        guard case .bool(let requested) = value else {
            throw ToolFailureError("pixels must be true or false.", argumentPath: "args.pixels", accepted: "true | false",
                effects: .none, nextCall: ToolFailureError.call("app", ["find": .string("mac.look")]),
                code: "invalid_pixels", status: .refused, instruction: "Set args.pixels to a boolean.", recovery: .correctArguments)
        }
        guard requested else { return false }
        for key in ["app", "part", "window"] {
            guard let selector = input[key], selector != .null else { continue }
            if case .string(let text) = selector,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            return false
        }
        return true
    }

    static func desktopPixels(turn: Turn, invocation: ChatToolInvocation,
        context: MacOperationContext,
        input: [String: JSONValue],
        source: any MacScreenCaptureSource = defaultMacScreenCaptureSource(),
        renderer: any MacScreenImageRenderer = defaultMacScreenImageRenderer(),
        accessibility: any MacAXElementSource = defaultMacAXElementSource()
    ) async -> JSONValue {
        var desktopEffects = "none"
        func failed(_ code: String, _ detail: String, instruction: String, remedy: JSONValue? = nil) -> JSONValue {
            .object(["status": .string(code == "cancelled" ? "cancelled" : "failed"),
                "reason": .string(code), "error": .string(code), "detail": .string(detail),
                "effects": .string(desktopEffects), "image_pixels": .bool(false),
                "remedy": remedy ?? Repair.reconcile(instruction: instruction, nextCall: .object([
                    "tool": .string("app"), "input": .object(["action": .string("mac.menu"), "args": .object([:])]),
                ]))])
        }
        func cancelled() -> JSONValue {
            failed("cancelled", "Desktop capture was cancelled.", instruction: "The capture stopped; no image was delivered.",
                remedy: Repair.terminal(instruction: "The capture was cancelled. No further capture runs for this request."))
        }
        guard invocation.imageSink != nil else {
            return failed("image_delivery_unavailable", "This text-only call cannot display desktop pixels.",
                instruction: "Request pixels from a model turn's call.",
                remedy: Repair.terminal(instruction: "This call has no image delivery channel. Request pixels from a model turn's call if an image is needed."))
        }
        guard !Task.isCancelled else { return cancelled() }
        guard source.isScreenRecordingTrusted() else {
            return failed("screen_recording_not_trusted", "Screen Recording permission is missing. No permission prompt was opened.",
                instruction: "Ask the user to enable Screen Recording.", remedy: MacScreenCaptureFailure.screenRecordingNotTrusted.remedy())
        }
        desktopEffects = "unknown"
        do {
            if let refusal = try await MacControl().wakeScreenIfCovered(action: "view", body: input, turn: turn, context: context) {
                return refusal.output
            }
        } catch is CancellationError { return cancelled() }
        catch let covered as MacScreenLock.Covered {
            if covered.code == "human_takeover" || covered.code == "user_active" || covered.code == "mac_locked" || covered.detail == MacWakeGuard.notOnConsoleRefusal {
                return failed(covered.code, covered.detail, instruction: covered.detail,
                    remedy: .object(["kind": .string("inspect"), "instruction": .string(covered.detail)]))
            }
            return failed(covered.code, covered.detail,
                instruction: "Wake the screen, then capture again; no capture was delivered.",
                remedy: Repair.remedy(owner: "Mac display",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("mac.look")])]),
                        tap: "sign in on the Mac, only if a password prompt remains",
                    instruction: "Use mac.look (it wakes the screen first), then capture again; only a password prompt needs the user."))
        } catch {
            return failed("desktop_wake_failed", error.localizedDescription,
                instruction: "Inspect the current app's text and controls; correct the reported wake failure before requesting pixels.")
        }
        guard !Task.isCancelled else { return cancelled() }
        guard var windows = desktopWindowInventory() else {
            return failed("desktop_window_list_unavailable", "The desktop window list could not be read for masking. No image was delivered.",
                instruction: "Read the front app's text and controls to establish available coverage; desktop masking needs a readable window list.")
        }
        for _ in 0..<15 {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return cancelled() }
            guard !Task.isCancelled else { return cancelled() }
            guard let again = desktopWindowInventory() else {
                return failed("desktop_window_list_unavailable", "The desktop window list could not be refreshed for masking. No image was delivered.",
                    instruction: "Read the front app's text and controls to establish available coverage; desktop masking needs a readable window list.")
            }
            if NSArray(array: windows).isEqual(to: again) { break }
            windows = again
        }
        let shot: MacScreenShot
        guard !Task.isCancelled else { return cancelled() }
        switch await source.capture(rect: nil, context: context) {
        case .failure(let failure): return failed(failure.rawValue, failure.errorDescription ?? failure.rawValue,
            instruction: "Use the capture cause's remedy.", remedy: failure.remedy())
        case .success(let captured): shot = captured
        }
        guard !Task.isCancelled else { return cancelled() }
        guard let settled = desktopWindowInventory() else {
            return failed("desktop_window_list_unavailable", "The capture-time desktop window list could not be read for masking. No image was delivered.",
                instruction: "Read the front app's text and controls to establish available coverage; desktop masking needs a readable window list.")
        }
        guard desktopWindowsHeld(windows, through: settled) else {
            return failed("desktop_windows_changed", "A desktop window moved or closed during capture. No image was delivered.",
                instruction: "Inspect the current text and controls; request pixels only after the windows stop moving.")
        }
        let shotWindows = Set(windows.compactMap { $0[kCGWindowNumber as String] as? Int })
        let appeared = settled.filter { !shotWindows.contains($0[kCGWindowNumber as String] as? Int ?? -1) }
        guard !Task.isCancelled else { return cancelled() }
        guard shot.pixelWidth > 0, shot.pixelHeight > 0,
              Double(shot.pixelWidth) * Double(shot.pixelHeight) <= 40_000_000 else {
            return failed("desktop_image_size_unsupported", "Desktop capture has invalid dimensions or exceeds 40 megapixels.",
                instruction: "Read the app's text and controls, then request a specific app or region within the image limit.")
        }
        let long = Double(max(shot.pixelWidth, shot.pixelHeight)), short = Double(min(shot.pixelWidth, shot.pixelHeight))
        let scale = min(1, 1568 / long, 768 / short, (1_150_000 / (long * short)).squareRoot())
        guard let image = shot.cgImage else {
            return failed("desktop_image_missing", "Desktop capture returned no image.",
                instruction: "Inspect text and controls; repair the capture source before requesting more desktop pixels.")
        }
        let layers: [DesktopLayer]
        do { layers = try await desktopLayers(shot: shot, windows: windows, appeared: appeared, scale: scale,
            source: source, accessibility: accessibility, context: context) }
        catch is CancellationError { return cancelled() }
        catch {
            let failure = error as? ToolFailureError
            return failed(failure?.code ?? "desktop_masking_failed", ChatToolOutcome.errorMessage(error),
                instruction: failure?.instruction ?? "Inspect text and controls; repair desktop masking before requesting more pixels.",
                remedy: failure?.code == "accessibility_not_trusted" ? MacFourVerbsReply.privacyRemedy("accessibility_not_trusted") : nil)
        }
        let maskedWindows = layers.filter { $0.image == nil }.count
        guard let masked = composeDesktop(shot: shot, image: image, layers: layers, scale: scale) else {
            return failed("desktop_mask_render_failed", "Desktop preview rendering failed while applying safe masks. No image was delivered.",
                instruction: "Inspect text and controls; repair mask rendering before requesting more desktop pixels.")
        }
        let maskedShot = MacScreenShot(bounds: shot.bounds,
            pixelWidth: masked.width, pixelHeight: masked.height, cgImage: masked)
        guard !Task.isCancelled else { return cancelled() }
        guard let capture = MacImageCapture.composing(shot.capture, layers: layers.map({ ($0.number, $0.image != nil, $0.capture) })) else {
            MacImageFrames.markUnavailable(turn: turn)
            return failed("capture_timestamp_unavailable", "Desktop capture is missing a required capture timestamp. No image was delivered.",
                instruction: "Inspect text and controls; repair the capture source before requesting more desktop pixels.")
        }
        guard let png = renderer.renderPNG(shot: maskedShot, placements: [], secretFrames: [], downscale: 1) else {
            return failed("image_encode_failed", "Desktop image encoding failed.",
                instruction: "Inspect text and controls; repair image encoding before requesting more desktop pixels.")
        }
        let delivered = LocalToolImage.deliverPNG(png, name: LocalToolImage.screenshotName(of: "the primary desktop", source: "primary-desktop"),
            width: masked.width, height: masked.height, sink: invocation.imageSink)
        let reply = ToolResult(delivered)
        guard case .object(var result) = delivered else { return delivered }
        result["capture_scope"] = .string("primary_desktop")
        result["captured_at"] = .string(capture.timestamp)
        result["verification_scope"] = .string("visual_observation_only")
        result["masked_windows"] = .int(Int64(maskedWindows))
        let maskingFailures: [JSONValue] = layers.compactMap { layer in
            guard let failure = layer.inspectionFailure else { return nil }
            return .object(["window_id": .int(Int64(layer.number)), "message": .string(failure)])
        }
        if !maskingFailures.isEmpty { result["masking_failures"] = .array(maskingFailures) }
        var note = """
            Primary-display pixels, bounded so the model sees them at the receipt's own size (short side ≤ 768 px). Secret fields are masked; \
            windows whose contents could not be safely inspected are masked in full. Inspect the image to assess the outcome; capture success \
            alone does not verify an action. Protected content may be unavailable.
            """
        if reply.said("ok"), reply.status == result["status"]?.stringValue, let id = result["name"]?.stringValue {
            let frame = MacImageFrames.remember(MacScreenViewGeometry(bounds: shot.bounds, pixelWidth: masked.width,
                pixelHeight: masked.height, capture: capture), id: id, turn: turn)
            result["image"] = frame.fields
            if let deliveryNote = result["note"]?.stringValue { note += " " + deliveryNote }
            note += " " + frame.words
        }
        result["note"] = .string(note)
        return .object(result)
    }

    struct DesktopLayer {
        let number: Int
        let frame: MacAXFrame
        let image: CGImage?
        let secrets: [MacAXFrame]
        var capture: MacImageCapture? = nil
        var inspectionFailure: String? = nil
    }

    private static func desktopLayers(
        shot: MacScreenShot, windows: [[String: Any]], appeared: [[String: Any]] = [], scale: Double,
        source: any MacScreenCaptureSource, accessibility: any MacAXElementSource, context: MacOperationContext
    ) async throws -> [DesktopLayer] {
        guard shot.bounds.w > 0, shot.bounds.h > 0,
              [shot.bounds.x, shot.bounds.y, shot.bounds.w, shot.bounds.h].allSatisfy(\.isFinite) else {
            throw ToolFailureError("Desktop masking found invalid capture bounds. No image was delivered.", effects: .none,
                code: "desktop_capture_bounds_invalid", instruction: "Inspect text and controls; repair the capture bounds before requesting desktop pixels.")
        }
        guard accessibility.isTrusted() else {
            throw ToolFailureError(
                "Accessibility permission is required for desktop masking. No permission prompt was opened; no image was delivered.", effects: .none,
                code: "accessibility_not_trusted", instruction: "Ask the user to enable NativeAgent in System Settings > Privacy & Security > Accessibility.")
        }
        let geometry = MacScreenViewGeometry(shot: shot)
        let pixelsPerPoint = Double(shot.pixelWidth) / shot.bounds.w
        var layers: [DesktopLayer] = []
        var rootsByPID: [Int32: [MacAXWindowHandle]] = [:]
        let capture = await source.windowCapture(context: context)
        let budget = Date().addingTimeInterval(desktopMaskingBudget)
        var chromeByPID: [Int32: Bool] = [:]
        var framesByPID: [Int32: [MacAXFrame]] = [:]
        var clean: [(root: MacAXWindowIdentity, inspected: Bool, again: Bool)] = []
        for window in windows + appeared {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            framesByPID[pid, default: []].append(MacAXFrame(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height))
        }
        func near(_ a: MacAXFrame, _ b: MacAXFrame) -> Bool {
            abs(a.x - b.x) <= 2 && abs(a.y - b.y) <= 2 && abs(a.w - b.w) <= 2 && abs(a.h - b.h) <= 2
        }
        for window in windows {
            guard !Task.isCancelled else { throw CancellationError() }
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else {
                throw ToolFailureError("Desktop masking could not read a window's bounds. No image was delivered.", effects: .none,
                    code: "desktop_window_bounds_unavailable",
                        instruction: "Inspect text and controls; repair the window inventory before requesting desktop pixels.")
            }
            let frame = MacAXFrame(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height)
            guard [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite) else {
                throw ToolFailureError("Desktop masking found invalid window bounds. No image was delivered.", effects: .none,
                    code: "desktop_window_bounds_invalid", instruction: "Inspect text and controls; repair the window bounds before requesting desktop pixels.")
            }
            guard geometry.intersects(frame),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            if isChrome(window, cache: &chromeByPID) { continue }
            let display = CGRect(x: shot.bounds.x, y: shot.bounds.y, width: shot.bounds.w, height: shot.bounds.h)
            if desktopCovered(rect.intersection(display), by: layers.map { CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.w,
                height: $0.frame.h) }) { continue }
            let number = window[kCGWindowNumber as String] as? Int ?? -1
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32 else {
                throw ToolFailureError("Desktop masking could not identify a window's app. No image was delivered.", effects: .none,
                    code: "desktop_window_owner_unavailable",
                        instruction: "Inspect text and controls; repair the window-owner inventory before requesting desktop pixels.")
            }
            guard Date() < budget else {
                layers.append(DesktopLayer(number: number, frame: frame, image: nil, secrets: []))
                continue
            }
            let share = Date().addingTimeInterval(budget.timeIntervalSinceNow / 2)
            var inspection = context
            let deadline = ContinuousClock.now.advanced(by: .seconds(max(0, share.timeIntervalSinceNow)))
            inspection.deadline = context.deadline.map { min($0, deadline) } ?? deadline
            if rootsByPID[pid] == nil {
                rootsByPID[pid] = accessibility.windowRoots(pid: pid, context: inspection)
            }
            guard Date() < share else {
                layers.append(DesktopLayer(number: number, frame: frame, image: nil, secrets: []))
                continue
            }
            let roots = rootsByPID[pid, default: []]
            let matches = roots.filter { $0.identity.frame.map { near($0, frame) } ?? false }
            var inspectionFailure: String?
            var imageTargets: [MacImageCapture.PointTarget] = []
            func fields(_ root: MacAXWindowHandle, in geometry: MacScreenViewGeometry, recordTargets: Bool = false) -> [MacAXFrame]? {
                let nodes: [MacAXNode]
                do {
                    nodes = try MacScreenViewTextRedaction.inspectSecretFields(
                        source: accessibility, root: root.ref, deadline: share, context: inspection)
                } catch {
                    inspectionFailure = (error as? SenseFailure)?.message ?? error.localizedDescription
                    return nil
                }
                guard let secrets = MacScreenViewTextRedaction.secretFrames(nodes: nodes, geometry: geometry, deadline: share,
                    context: inspection) else { return nil }
                if recordTargets {
                    imageTargets = MacImageCapture.pointTargets(nodes: nodes, pid: pid,
                        deadline: share, source: defaultMacAXActSource(), context: inspection)
                }
                return secrets
            }
            if matches.count == 1, let root = matches.first, let rootFrame = root.identity.frame,
               framesByPID[pid, default: []].filter({ near($0, rootFrame) }).count == 1 {
                if let before = fields(root, in: geometry, recordTargets: true),
                   case .success(let own) = await capture(number, max(1, Int((frame.w * pixelsPerPoint * scale).rounded()))),
                   let image = own.cgImage,
                   accessibility.windowRoots(pid: pid, context: inspection)
                       .contains(where: { $0.identity == root.identity }),
                   let after = fields(root, in: geometry), Set(after) == Set(before) {
                    layers.append(DesktopLayer(number: number, frame: frame, image: image, secrets: before,
                        capture: own.capture?.recordingTargets(imageTargets)))
                    continue
                }
            } else if matches.isEmpty {
                let shown = roots.compactMap { root in root.identity.frame.flatMap { real in
                    Self.desktopShrunk(frame, from: real) ? (root, MacScreenViewGeometry(bounds: real, pixelWidth: 1, pixelHeight: 1)) : nil } }
                func holdNoSecret(again: Bool) -> Bool {
                    shown.allSatisfy { root, real in
                        if let known = clean.first(where: { $0.root == root.identity }), !again || known.again { return known.inspected }
                        let inspected = fields(root, in: real)?.isEmpty == true
                        clean.removeAll { $0.root == root.identity }
                        clean.append((root.identity, inspected, again))
                        return inspected
                    }
                }
                let legible = shown.map { frame.w / $0.1.bounds.w * pixelsPerPoint * scale }.max() ?? .infinity
                if !shown.isEmpty, legible <= Self.desktopIllegibleDensity,
                   case .success(let own) = await capture(number, max(1, Int((frame.w * pixelsPerPoint * scale).rounded()))),
                   let image = own.cgImage {
                    layers.append(DesktopLayer(number: number, frame: frame, image: image, secrets: [], capture: own.capture))
                    continue
                }
                if !shown.isEmpty, holdNoSecret(again: false),
                   case .success(let own) = await capture(number, max(1, Int((frame.w * pixelsPerPoint * scale).rounded()))),
                   let image = own.cgImage, holdNoSecret(again: true) {
                    layers.append(DesktopLayer(number: number, frame: frame, image: image, secrets: [], capture: own.capture))
                    continue
                }
            }
            layers.append(DesktopLayer(number: number, frame: frame, image: nil, secrets: [],
                inspectionFailure: inspectionFailure))
        }
        var late: [DesktopLayer] = []
        for window in appeared {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            let frame = MacAXFrame(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height)
            guard [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite), geometry.intersects(frame),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            if isChrome(window, cache: &chromeByPID) { continue }
            late.append(DesktopLayer(number: window[kCGWindowNumber as String] as? Int ?? -1, frame: frame, image: nil, secrets: []))
        }
        return late + layers
    }

    static func composeDesktop(shot: MacScreenShot, image: CGImage, layers: [DesktopLayer], scale: Double) -> CGImage? {
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard shot.bounds.w > 0, shot.bounds.h > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let scaleX = Double(width) / shot.bounds.w, scaleY = Double(height) / shot.bounds.h
        func rect(_ frame: MacAXFrame) -> CGRect {
            let x = (frame.x - shot.bounds.x) * scaleX, w = frame.w * scaleX, h = frame.h * scaleY
            let y = Double(height) - (frame.y - shot.bounds.y) * scaleY - h
            return CGRect(x: x, y: y, width: w, height: h)
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0.08, alpha: 1)
        for layer in layers { context.fill(rect(layer.frame)) }
        for layer in layers.reversed() {
            guard let own = layer.image else { context.fill(rect(layer.frame)); continue }
            context.draw(own, in: rect(layer.frame))
            for secret in layer.secrets { context.fill(rect(secret)) }
        }
        return context.makeImage()
    }

    static func desktopShrunk(_ shown: MacAXFrame, from real: MacAXFrame) -> Bool {
        guard shown.w > 0, shown.h > 0, real.h > 0, real.w >= shown.w * 1.5, real.h >= shown.h * 1.5 else { return false }
        return abs(real.w / real.h - shown.w / shown.h) <= 0.03 * (real.w / real.h)
    }

    static func desktopCovered(_ rect: CGRect, by covers: [CGRect]) -> Bool {
        var pieces = [rect]
        for cover in covers {
            pieces = pieces.flatMap { piece -> [CGRect] in
                let cut = piece.intersection(cover)
                guard !cut.isNull, cut.width > 0, cut.height > 0 else { return [piece] }
                return [CGRect(x: piece.minX, y: piece.minY, width: piece.width, height: cut.minY - piece.minY),
                        CGRect(x: piece.minX, y: cut.maxY, width: piece.width, height: piece.maxY - cut.maxY),
                        CGRect(x: piece.minX, y: cut.minY, width: cut.minX - piece.minX, height: cut.height),
                        CGRect(x: cut.maxX, y: cut.minY, width: piece.maxX - cut.maxX, height: cut.height)]
                    .filter { $0.width > 0 && $0.height > 0 }
            }
            if pieces.isEmpty { return true }
        }
        return false
    }

    static let desktopMaskingBudget: TimeInterval = 4.8
    static let desktopIllegibleDensity = 0.3

    static func isChrome(_ window: [String: Any], cache: inout [Int32: Bool]) -> Bool {
        guard let pid = window[kCGWindowOwnerPID as String] as? Int32 else { return false }
        if let known = cache[pid] { return known }
        let chrome = SystemMacVisualObstructionProbe.isSystemChrome(pid: pid)
        cache[pid] = chrome
        return chrome
    }


    private static func desktopWindowsHeld(_ before: [[String: Any]], through after: [[String: Any]]) -> Bool {
        let now = Dictionary(after.compactMap { window in (window[kCGWindowNumber as String] as? Int).map { ($0, window) } },
                             uniquingKeysWith: { first, _ in first })
        let retained = before.compactMap { $0[kCGWindowNumber as String] as? Int }
        let kept = Set(retained)
        guard retained == after.compactMap({ $0[kCGWindowNumber as String] as? Int }).filter(kept.contains) else { return false }
        return before.allSatisfy { window in
            guard let number = window[kCGWindowNumber as String] as? Int, let held = now[number] else { return false }
            return NSDictionary(dictionary: window).isEqual(to: held)
        }
    }

    private static func desktopWindowInventory() -> [[String: Any]]? {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }
        let keys = [kCGWindowNumber, kCGWindowOwnerPID, kCGWindowOwnerName, kCGWindowLayer, kCGWindowBounds, kCGWindowAlpha]
            .map { $0 as String }
        return windows.filter { window in
            !((window[kCGWindowNumber as String] as? Int).map(PersonOnlyWindows.contains(number:)) ?? false)
        }.map { window in
            window.filter { keys.contains($0.key) }
        }
    }
}
