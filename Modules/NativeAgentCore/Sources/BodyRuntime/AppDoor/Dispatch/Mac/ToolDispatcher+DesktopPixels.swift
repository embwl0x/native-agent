import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import Darwin
import NativeAgentShared
import CoreGraphics
import SenseCore
// Blueprint: | `ToolDispatcher+DesktopPixels.swift` | `ToolDispatcher`, `desktopPixelsRequested` (an app, part or window asks for that window, not the desktop), `desktopPixels`: the primary screen as the user sees it, in one picture; `screenPixels`: what every picture of the screen needs first, a model turn to show it in, the Screen Recording grant and a screen that is awake; settled saves |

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
                owner: "Full Mac access", tap: "NativeAgent > Trust > What I may do > Standing > Full Mac", personDecides: true,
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
            guard unsafe CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
                throw ToolFailureError("The active display list was empty or unreadable.", effects: .none,
                    tap: "Mac > display connection", personDecides: true, code: "active_displays_unavailable",
                    instruction: "Ask the user to connect or wake a display before saving a screenshot.")
            }
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard unsafe CGGetActiveDisplayList(count, &displays, &count) == .success else {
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
            if complete, !exit.stopped {
                do {
                    return try ScreenshotSaved(path: path.path, pictures: saved.map {
                        PictureFile(path: $0.path, mime: "image/png", byteSize: try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                    }, detail: exit.terminationError ?? "Saved; I was not shown the pixels.").answer(status: "saved", ["effects": .string("occurred")])
                } catch { return ChatToolOutcome.failure(error: error, tool: "mac_screenshot_save", effects: ToolFailureError.Effects.occurred) }
            }
            let detail: String
            if let failure = exit.terminationError {
                detail = failure
            } else if let launchError = exit.launchError {
                detail = "screencapture could not start: \(launchError)"
            } else if exit.stopped {
                detail = "Screenshot save stopped; observed \(saved.count) of \(paths.count) saved files."
            } else {
                detail = "screencapture exited \(exit.code): \(output.stderr); saved \(saved.count) of \(paths.count) files."
            }
            return .object(["status": .string(exit.stopped ? "stopped" : "failed"),
                "path": .string(path.path), "paths": .array(saved.map { .string($0.path) }), "ran": .bool(exit.launched),
                "effects": .string(!exit.launched ? "none" : complete ? "occurred" : saved.isEmpty ? "unknown" : "partial"),
                "detail": .string(detail),
                "reason": .string(exit.stopped ? "screenshot_save_stopped"
                    : exit.launchError != nil ? "screenshot_process_launch_failed" : "screenshot_save_incomplete"),
                "remedy": Repair.reconcile(
                    instruction: "Inspect the destination directory and retained paths before another save; files may already exist.",
                    nextCall: .object(["tool": .string("app"), "input": .object([
                        "action": .string("files.list"), "args": .object(["path": .string(path.deletingLastPathComponent().path)]),
                    ])]))])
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

    static func desktopPixels(turn: Turn, invocation: ChatToolInvocation, context: MacOperationContext,
                              input: [String: JSONValue]) async -> JSONValue {
        await screenPixels(turn: turn, invocation: invocation, context: context, input: input) { source, sink in
            let shot = try await source.captureDesktop(context: context)
            guard let image = shot.cgImage,
                  let picture = LocalToolImage.picture(image, points: max(shot.bounds.w, shot.bounds.h), within: sink.limit) else {
                throw MacScreenCaptureFailure.encodeFailed
            }
            let delivered = LocalToolImage.deliver(picture, name: LocalToolImage.screenshotName(of: "the primary desktop", source: "primary-desktop"), sink: sink)
            guard let result = delivered.objectValue, ToolResult(delivered).said("ok"),
                  result["image_pixels"] == .bool(true), let id = result["name"]?.stringValue else { return delivered }
            let frame = MacImageFrames.remember(MacScreenViewGeometry(bounds: shot.bounds, pixelWidth: picture.width,
                pixelHeight: picture.height, capture: shot.capture), id: id, turn: turn)
            return try MacLook(note: [
                "The primary screen as the user sees it, without NativeAgent's own windows (mac.look app:\"NativeAgent\" shows those). "
                    + "Inspect it to assess the outcome; a capture alone does not verify an action. Protected video shows black.",
                result["note"]?.stringValue, frame.words,
            ].compactMap { $0 }.joined(separator: " "), name: id, width: picture.width, height: picture.height, imagePixels: true,
                capturedAt: shot.capture?.timestamp, image: frame.fields).answer(status: "ok")
        }
    }

    static func screenPixels(turn: Turn, invocation: ChatToolInvocation, context: MacOperationContext, input: [String: JSONValue],
                             look: (SystemMacScreenCaptureSource, LocalToolImage.Sink) async throws -> JSONValue) async -> JSONValue {
        var desktopEffects = "none"
        func failed(_ code: String, _ detail: String, instruction: String, remedy: JSONValue? = nil) -> JSONValue {
            .object(["status": .string(code == "cancelled" ? "cancelled" : "failed"),
                "reason": .string(code), "error": .string(code), "detail": .string(detail),
                "effects": .string(desktopEffects), "image_pixels": .bool(false),
                "remedy": remedy ?? Repair.reconcile(instruction: instruction, nextCall: .object([
                    "tool": .string("app"), "input": .object(["action": .string("mac.menu"), "args": .object([:])]),
                ]))])
        }
        func failed(_ failure: MacScreenCaptureFailure) -> JSONValue {
            failed(failure.rawValue, failure.errorDescription ?? failure.rawValue, instruction: "Use the capture cause's remedy.",
                remedy: failure.remedy())
        }
        func cancelled() -> JSONValue {
            failed("cancelled", "Desktop capture was cancelled.", instruction: "The capture stopped; no image was delivered.",
                remedy: Repair.terminal(instruction: "The capture was cancelled. No further capture runs for this request."))
        }
        guard let sink = invocation.imageSink else {
            return failed("image_delivery_unavailable", "This text-only call cannot display desktop pixels.",
                instruction: "Request pixels from a model turn's call.",
                remedy: Repair.terminal(instruction: "This call has no image delivery channel. Request pixels from a model turn's call if an image is needed."))
        }
        guard !Task.isCancelled else { return cancelled() }
        let source = SystemMacScreenCaptureSource()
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
        do { return try await look(source, sink) }
        catch is CancellationError { return cancelled() }
        catch { return failed(error as? MacScreenCaptureFailure ?? .operationFailed("screen capture", error.localizedDescription)) }
    }
}
