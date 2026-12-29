import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import DeskCore
import ProviderRouting
import MacNerves
import NativeAgentShared
// Blueprint: | `ToolDispatcher+MacVerbs.swift` | Resolve live Mac targets, run checked gestures and report observed effects |

extension ToolDispatcher {
    @concurrent public func openScreenWatch(turn: Turn, invocation: ChatToolInvocation, _ request: MacScreenWatch.Request, hands: Bool,
        surface: String) async throws -> MacScreenWatch {
        let scene = SwiftToolDispatcherFourVerbLiveScene()
        let verbs: @Sendable () async throws -> MacFourVerbs = {
            let access = try await self.fullMacToolAccess(turn: turn, surface: surface)
            guard access.accessibilityAllowed else {
                throw MacScreenWatch.Refusal(receipt: self.macControlCategoryNeedEnvelope(invocation: invocation,
                    categories: ["accessibility"], mode: hands ? .write : .read,
                    why: "Screen control lets me read and control apps on your Mac.")
                    ?? ChatToolOutcome.failure(error: AutonomyGateError.toolDenied(
                        reason: "Trust Full Mac Accessibility category is not active for screen.watch"), tool: "screen.watch"))
            }
            let host = makeMacControl(policyProvider: TrustCenterMacControlPolicyProvider(admittedPolicy: access.macPolicy, dataRoot: self.dataRoot),
                                      auditDataRoot: self.dataRoot)
            return MacFourVerbs(host: host, supplementalSource: SwiftToolDispatcherFourVerbPerceptionSource(
                invocation: invocation,
                host: host, liveScene: scene))
        }
        return try await verbs().watch(request, dataRoot: dataRoot, hands: hands ? verbs : nil,
                                       turn: turn, context: invocation.macContext(dataRoot: dataRoot),
                                       authority: { try await self.fullMacToolAccess(turn: turn, surface: surface).accessibilityAllowed })
    }

    static func unwrappingScreenAddress(_ input: [String: JSONValue]) -> [String: JSONValue] {
        MacAppActGate.unwrappingScreenAddress(input)
    }

    @concurrent func impl_mac_four_verbs_tool(turn: Turn, invocation: ChatToolInvocation,
        tool: String,
        input: [String: JSONValue],
        surface: String, steps: [MacActStep] = []
    ) async throws -> JSONValue {
        if invocation.waitDeadline == nil, ["act", "screen"].contains(tool) {
            do {
                let base = Double(MacControl.operationTimeoutSeconds(action: tool, body: input))
                return try await OperationWaitBudget.withDeadline(
                    seconds: tool == "act" ? max(base, min(base + MacActArgs.waitSeconds(steps), 180)) : base,
                    budget: .init(deadline: invocation.waitDeadline)
                ) { budget in
                    try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.with(\.waitDeadline, budget.deadline), tool: tool, input: input,
                        surface: surface, steps: steps)
                }
            } catch is OperationWaitBudget.Exceeded {
                return MacControl.deadlineResult(action: tool).told(readContent: invocation.readContent)
            }
        }
        if invocation.observationMode != .passive,
           input["__sense_app_observation"] == .bool(true) || invocation.passiveObservation {
            return try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.with(\.observationMode, .passive), tool: tool, input: input,
                surface: surface, steps: steps)
        }
        let filtered = input.filter {
            !(["direction", "button"].contains($0.key) && ($0.value == .string("")))
        }
        let input = tool == "act" ? Self.unwrappingScreenAddress(filtered) : filtered
        if invocation.observationMode != .passive,
           let continuation = turn.macContinuation, continuation.isPending,
           let refusal = continuation.refusal(context: invocation.macContext(dataRoot: dataRoot)) {
            return .object(["ok": .bool(false), "text": .string(refusal), "effects": .string("none"),
                "detail": .object(["error": .string("continuation_unavailable")])])
        }
        let access = try await fullMacToolAccess(turn: turn, surface: surface)
        guard access.accessibilityAllowed else {
            if let need = macControlCategoryNeedEnvelope(invocation: invocation,
                categories: ["accessibility"], mode: ["screen", "wait", "point"].contains(tool) ? .read : .write,
                why: "Screen control lets me read and control apps on your Mac."
            ) { return need }
            throw AutonomyGateError.toolDenied(
                reason: "Trust Full Mac Accessibility category is not active for \(tool)"
            )
        }
        if tool == "screen", input["__sense_app_material"] != .bool(true), try Self.desktopPixelsRequested(input) {
            return try await fourVerbDesktopPixels(turn: turn, invocation: invocation, input: input)
        }
        if tool == "screen", input["__sense_app_material"] != .bool(true), let app = input["app"]?.trimmedString, MacBackgroundSight.isSelf(app) {
            return await Self.ownWindowPixels(turn: turn, invocation: invocation, context: invocation.macContext(dataRoot: dataRoot), input: input)
        }
        let context = invocation.macContext(dataRoot: dataRoot)
        let impl = makeMacControl(policyProvider: TrustCenterMacControlPolicyProvider(admittedPolicy: access.macPolicy, dataRoot: dataRoot),
            auditDataRoot: dataRoot
        )
        let host = MacMotorCount(impl)
        if tool == "screen", input["__sense_app_material"] == .bool(true) {
            return try await fourVerbAppMaterial(host: host, turn: turn, invocation: invocation, input: input, context: context)
        }
        if tool == "screen", let corner = senseAppCorner(input), case .app(let bundle) = corner, !invocation.readingRaw {
            return try await fourVerbSenseAppRead(corner: corner, bundle: bundle, turn: turn, invocation: invocation, tool: tool,
                input: input, surface: surface)
        }
        return try await runMacVerb(tool, input: input, steps: steps, turn: turn, invocation: invocation,
            host: host, context: context, access: access)
    }

    @concurrent private func runMacVerb(_ tool: String, input: [String: JSONValue], steps: [MacActStep], turn: Turn,
        invocation: ChatToolInvocation, host: MacMotorCount, context: MacOperationContext, access: FullMacToolAccess) async throws -> JSONValue {
        let previewCaption = MacScreenPreviewCaption.intent(tool: tool, input: input)
        if let publish = turn.screenPreview, let previewCaption {
            await publish(MacScreenPreviewUpdate(image: nil, caption: previewCaption, at: Date()))
        }
        let pixels = tool == "screen" || tool == "act"
            ? FourVerbPixelAttachment(part: input["part"]?.trimmedString, forced: tool == "screen" && input["pixels"] == .bool(true),
                                      forAct: tool == "act", turn: turn, invocation: invocation) : nil
        func withPixels(_ observed: MacFourVerbsReply) -> MacFourVerbsReply {
            guard let pixels, let verdict = pixels.attach() else { return observed }
            var detail = observed.detail
            if !pixels.forAct { detail["pixel_capture_status"] = .string(verdict.line) }
            detail["pixels"] = verdict.fields
            if !pixels.forAct { detail["image"] = pixels.imageFrame ?? .null }
            else if let image = pixels.imageFrame { detail["result_image"] = image }
            if let change = pixels.pictureChange { detail["picture_change"] = change }
            return MacFourVerbsReply(ok: observed.ok, text: observed.text + "\n" + verdict.line, detail: detail)
        }
        var verbs = MacFourVerbs(
            host: host,
            supplementalSource: SwiftToolDispatcherFourVerbPerceptionSource(
                invocation: invocation,
                host: host,
                liveScene: invocation[MacCallScene.self],
                previewCaption: previewCaption,
                pixels: pixels
            ), flowRoot: dataRoot, flowSession: turn.verifiedSessionID
        )
        if tool == "go" {
            verbs.browserTab = { pid in
                await NativeAgentEngine.live.chrome.bodyTabs(for: pid).map { (url: $0.active?.url, observedAt: $0.observedAt) }
            }
        }
        let sight = Mutex((app: "", values: [String](), window: Optional<MacRoomWindow>.none))
        if tool == "act" || (tool == "screen" && input["app"]?.trimmedString != nil) {
            verbs.sawWindow = { app, kind, values in
                sight.withLock { last in
                    let window = MacRoomWindow(app: app, kind: kind, readouts: values, before: last.app == app ? last.values : [])
                    last = (app, values, window)
                }
            }
        }
        let reply: MacFourVerbsReply
        switch tool {
        case "screen":
            let seen = await verbs.screen(part: input["part"]?.trimmedString, app: input["app"]?.trimmedString,
                window: input["window"]?.trimmedString, structured: input["structured"] == .bool(true), turn: turn, context: context)
            reply = seen.ok ? withPixels(seen) : seen
        case "act":
            let acted = try await fourVerbAct(verbs: verbs, input: input, steps: steps, turn: turn, context: context)
            let settled = MacFourVerbs.establishingWhereInputWentOut(withPixels(acted))
            if settled.detail["frame_id"] == .null {
                reply = MacFourVerbsReply(ok: settled.ok, text: settled.text, detail: settled.detail.filter { $0.key != "frame_id" })
            } else if settled.detail["frame_id"] == nil, let latest = await MacLookFrameStore.shared.latestFrameId(context: context) {
                reply = MacFourVerbsReply(ok: settled.ok, text: settled.text,
                                          detail: settled.detail.merging(["frame_id": .string(latest)]) { current, _ in current })
            } else { reply = settled }
        case "go":
            guard let name = input["name"]?.trimmedString else {
                throw AutonomyGateError.toolDenied(
                    reason: "go needs `name` — an app, a file or folder path, or a URL"
                )
            }
            if let continuation = turn.macContinuation, continuation.isPending,
               let app = continuation.app,
               name.caseInsensitiveCompare(app.name) != .orderedSame,
               name.caseInsensitiveCompare(app.bundleIdentifier ?? "") != .orderedSame {
                return .object(["ok": .bool(false), "text": .string(continuation.modelContext(context: context)), "effects": .string("none"),
                    "detail": .object(["error": .string("continuation_target_mismatch")])])
            }
            let went = await verbs.go(name, app: input["app"]?.stringValue, front: input["front"] == .bool(true), turn: turn, context: context)
            if name.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("x-apple.systempreferences") {
                let reach = await SystemPermissionPreflight.reachNow()
                reply = MacFourVerbsReply(ok: went.ok, text: went.text + "\n" + reach.text,
                                          detail: went.detail.merging(["grants": reach.detail]) { _, new in new })
            } else {
                reply = went
            }
        case "wait":
            reply = await verbs.wait(until: input["until"]?.trimmedString, seconds: input["seconds"]?.doubleValue, turn: turn, context: context)
        case "point":
            reply = await macPoint(input: input, turn: turn, context: context)
        default:
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher: '\(tool)' is not a four-verb tool"
            )
        }
        if let publish = turn.screenPreview,
           let settled = MacScreenPreviewCaption.settled(tool: tool, input: input, reply: reply) {
            await publish(MacScreenPreviewUpdate(image: nil, caption: settled, at: Date()))
        }
        if let window = sight.withLock({ $0.window }) {
            do { try await BodyField.require(invocation.bodyField).saw(window, in: dataRoot, acted: tool == "act" && reply.ok) }
            catch { nativeLog("The Mac operation returned, but its window could not be recorded: %@", error.localizedDescription) }
        }
        return try fourVerbResult(reply: reply, host: host, access: access, tool: tool, input: input)
    }

    @concurrent private func fourVerbDesktopPixels(turn: Turn, invocation: ChatToolInvocation, input: [String: JSONValue]) async throws -> JSONValue {
        let result = await Self.desktopPixels(turn: turn, invocation: invocation, context: invocation.macContext(dataRoot: dataRoot), input: input)
        if input["wrong"] == .bool(true), let corner = senseAppCorner(input) {
            return try await SenseDoor.read(corner: corner, address: input["part"]?.trimmedString, input: input,
                scope: turn.verifiedSessionID ?? "", operation: invocation.senseOperation(turn: turn), raw: { _ in result },
                material: { _, _ in throw SenseFailure(code: "source_unavailable",
                    message: "Desktop pixels are a raw view; app growth uses the running window's AX material.") })
        }
        if case .object(var fields) = result {
            fields["sense_provenance"] = .string("raw view · desktop pixels requested")
            return .object(fields)
        }
        return result
    }

    @concurrent private func fourVerbAppMaterial(host: MacMotorCount, turn: Turn, invocation: ChatToolInvocation, input: [String: JSONValue],
        context: MacOperationContext) async throws -> JSONValue {
        guard let bundle = input["app"]?.trimmedString, bundle != "*" else {
            throw SenseFailure(code: "source_unavailable", message: "App material needs a concrete already-running app.")
        }
        var body: [String: JSONValue] = ["grade": .string("look"),
            "app_map": .bool(true), "sense_material": .bool(true), "app": .string(bundle)]
        if let part = input["part"]?.trimmedString { body["seek"] = .string(part) }
        if let window = input["window"]?.trimmedString { body["window"] = .string(window) }
        let readBody = body
        let passive = input["__sense_app_observation"] == .bool(true) || invocation.passiveObservation
            || invocation.observationMode == .passive
        let frameSource = "sense:app:" + bundle + (passive ? ":watch" : "")
        var readContext = context
        readContext.observationMode = passive ? .passive : .interactive
        readContext.frameSource = frameSource
        let view = try await host.dispatch(action: "look", body: readBody, turn: turn,
            context: readContext)
        if passive, !view.ok, case .object(let output) = view.output, case .string(let message)? = output["message"] {
            throw SenseFailure(code: "source_unavailable", message: message)
        }
        guard view.ok, case .object(let output) = view.output, case .object(var tree)? = output["accessibility"] else {
            throw SenseFailure(code: "source_unavailable", message: "The app's accessibility material could not be read.")
        }
        let recognized = try await MacAppWindowText.read(bundleID: bundle, window: output["window_identity"],
            context: readContext)
        tree["seam"] = output["seam"]
        if case .object(let seam)? = output["seam"] { tree["renderer_wait_note"] = seam["renderer_wait_note"] }
        tree["recognized_text"] = recognized.rows
        tree["recognized_text_body"] = .string(recognized.text)
        tree["window_identity"] = output["window_identity"]
        tree["frame_id"] = output["frame_id"]
        tree["affordances"] = output["affordances"]
        tree["app_bundle_id"] = .string(bundle)
        return .object(tree)
    }

    @concurrent private func fourVerbSenseAppRead(corner: SenseCorner, bundle: String, turn: Turn, invocation: ChatToolInvocation, tool: String,
        input: [String: JSONValue], surface: String) async throws -> JSONValue {
        return try await SenseDoor.read(corner: corner, address: input["part"]?.trimmedString, input: input,
            scope: turn.verifiedSessionID ?? "",
            operation: invocation.senseOperation(turn: turn),
            raw: { operation in
                var operation = operation
                operation.options.raw = true
                return try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.serving(sense: operation), tool: tool,
                    input: input, surface: surface)
            },
            material: { raw, operation in
                _ = try Self.senseTextMaterial(raw)
                let materialInput = input.merging(["app": .string(bundle), "__sense_app_material": .bool(true)]) { _, new in new }
                return .accessibility(try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.serving(sense: operation),
                    tool: "screen", input: materialInput, surface: surface))
            })
    }

    @concurrent private func fourVerbAct(verbs: MacFourVerbs, input given: [String: JSONValue], steps: [MacActStep], turn: Turn, context: MacOperationContext) async throws
        -> MacFourVerbsReply {
        let (input, started) = try await Self.prepareAct(given, steps: steps, context: context)
        var context = started
        let text = input["text"]?.stringValue
        for key in ["seconds", "interval"] where input[key] != nil && input[key] != .null {
            guard let value = input[key]?.doubleValue, value.isFinite else {
                throw AutonomyGateError.toolDenied(reason: "act \(key) must be a finite number; nothing was run")
            }
        }
        if input["__sense_native_surface"] == .bool(true) {
            guard let app = input["app"]?.trimmedString, let target = input["target"]?.trimmedString,
                  let verb = (input["verb"]?.trimmedString).map({ $0 == "press" ? "click" : $0 }),
                  ["click", "type", "select", "focus", "toggle", "scroll"].contains(verb),
                  ["handle", "frame_id", "front", "steps", "to", "to_app", "seconds", "repeat", "interval", "holding", "button",
                      "scroll_amount"].allSatisfy({ input[$0] == nil || input[$0] == .null }) else {
                throw AutonomyGateError.toolDenied(
                    reason: "A native surface selection requires its app and current target, without foreground or gesture options.")
            }
            return await verbs.actNativeSurface(verb: verb, target: target, app: app,
                label: input["__sense_native_label"]?.trimmedString,
                text: text,
                mode: try MacActArgs.typeMode(input), turn: turn, context: context)
        }
        var window = input["window"]?.trimmedString
        var app = input["app"]?.trimmedString
        if let read = window, UUID(uuidString: read) != nil {
            guard let frame = await MacLookFrameStore.shared.frame(frameId: read, context: context), let looked = frame.windowIdentity,
                  looked.nativeWindow != nil else {
                return MacFourVerbsReply(ok: false, text: "The look \(read) is not the latest any more, or it read no window. Look again; nothing was sent.",
                    detail: ["error": .string(MacLookFrameStore.ResolveFailure.staleFrame.rawValue), "effects": .string("none")])
            }
            context.actWindow = looked
            app = app ?? frame.bundleId ?? frame.appName
            window = nil
        }
        let moveTo = input["verb"]?.trimmedString == "move" && input["at"] == nil && input["from"] == nil ? input["to"] : nil
        let place = try MacActArgs.imagePoint(input["at"] ?? input["from"] ?? moveTo).map {
            MacImagePlace(image: input["frame_id"]?.trimmedString ?? input["image"]?.trimmedString,
                at: $0, to: try moveTo == nil ? MacActArgs.imagePoint(input["to"]) : nil)
        }
        let absent: [JSONValue?] = [nil, .null, .string("")]
        let hasText = text?.isEmpty == false
        let focusType = input["verb"]?.trimmedString == "type" && input["target"]?.trimmedString == nil && input["handle"]?.trimmedString == nil
            && place == nil && steps.isEmpty && hasText
        if !absent.contains(input["handle"]) || place == nil && steps.isEmpty && input["target"]?.trimmedString == nil
            && !focusType && context.actAfter?.frame == nil && ["frame_id", "image"].contains(where: { !absent.contains(input[$0]) }) {
            return try await actOnHandle(verbs, input: input, turn: turn, context: context)
        }
        let usedReferences = steps.isEmpty ? [place?.image].compactMap { $0 } : steps.compactMap { $0.place?.image ?? $0.frameID }
        let nameSteps = !steps.isEmpty && steps.allSatisfy { $0.place == nil && $0.handle == nil }
            || steps.isEmpty && place == nil && input["target"]?.trimmedString != nil
        guard nameSteps || focusType || ["frame_id", "image"].allSatisfy({ key in
            absent.contains(input[key]) || (input[key]?.trimmedString).map { usedReferences.contains($0) || context.actAfter?.frame?.frameId == $0 } == true
        }) else {
            throw AutonomyGateError.toolDenied(reason: "A screen reference requires a handle or an image point; nothing was run")
        }
        let boundPlace: MacImagePlace?
        if let place, place.image == nil {
            guard let frame = MacImageFrames.frame(nil, turn: turn) else {
                throw AutonomyGateError.toolDenied(reason: """
                A point needs an image you have already seen. Read mac.look with pixels:true, then choose the point from that image; nothing \
                was run.
                """)
            }
            boundPlace = MacImagePlace(image: frame.id, at: place.at, to: place.to)
        } else { boundPlace = place }

        if !steps.isEmpty {
            return await verbs.act(verb: "", target: "", app: app, window: window,
                                    front: input["front"] == .bool(true), steps: steps, again: input["again"] == .bool(true), turn: turn, context: context)
        }
        let focusTarget: (String) -> String? = { verb in
            if ["key", "press"].contains(verb) { return input["text"]?.trimmedString }
            if verb == MacActVerb.goToFolder.rawValue || verb == "type" && hasText || MacFourVerbs.isScrollVerb(verb) || verb.lowercased() == MacActVerb.dismiss.rawValue { return "" }
            return nil
        }
        guard let verb = input["verb"]?.trimmedString else {
            throw AutonomyGateError.toolDenied(reason: "act needs a `verb` — say what to do (click, type, move, drag, scroll, key)")
        }
        guard let target = place != nil ? "" : input["target"]?.trimmedString ?? focusTarget(verb) else {
            throw AutonomyGateError.toolDenied(
                reason: verb == "go_to_folder" ? MacFourVerbs.folderNeeds
                    : "act \(verb) needs a `target` (the name of the thing) or a point (`at`: {x, y}; a drag also takes `to`)"
            )
        }
        let direction = verb == "scroll" ? try MacActArgs.scrollDirection(input["direction"]) : nil
        let button = try MacActArgs.mouseButton(input)
        let amount = try MacActArgs.scrollAmount(input["scroll_amount"])
        return await verbs.act(
            verb: direction.map { "scroll \($0)" } ?? verb,
            target: target,
            text: text,
            mode: try MacActArgs.typeMode(input),
            to: input["to"]?.trimmedString,
            toApp: input["to_app"]?.trimmedString,
            seconds: input["seconds"]?.doubleValue,
            repeat: input["repeat"].flatMap { value in
                if case .int(let count) = value { return Int(clamping: count) }
                return nil
            },
            interval: input["interval"]?.doubleValue,
            holding: input["holding"]?.trimmedString,
            button: button,
            scrollAmount: amount,
            app: app ?? (window == nil ? MacImageFrames.app(at: boundPlace, turn: turn) : nil),
            window: window,
            front: input["front"] == .bool(true),
            place: boundPlace, turn: turn, context: context
        )
    }

    private static func prepareAct(_ given: [String: JSONValue], steps: [MacActStep], context: MacOperationContext) async throws
        -> ([String: JSONValue], MacOperationContext) {
        var input = await Self.handlesOnLatestLook(given, context: context)
        if case .object(var after)? = input["after"], after["value"] == nil, after["expect"] == .string("text") {
            let replaces = ([nil, .null, .string(""), .string("replace")] as [JSONValue?]).contains(input["mode"])
            let typed = input["verb"]?.trimmedString == "type" && replaces && input["handle"]?.trimmedString != nil
                && (input["steps"] == nil || input["steps"] == .null) ? input["text"]?.stringValue : nil
            guard let expected = after["text"]?.stringValue ?? typed else {
                throw SenseFailure(code: "bad_input", message: "after {expect:\"text\"} needs its text, except on one type into a handle that replaces, "
                    + "where the text typed is expected. A type at the keyboard focus inserts at the caret; to replace there, press cmd+a first. Nothing was run.")
            }
            after["text"] = nil
            after["value"] = .string(SHA256Hex.of(utf8: expected))
            input["after"] = .object(after)
        }
        let text = input["text"]?.stringValue
        var context = context.startingAct()
        let cleanup = input["cleanup"] != nil && input["cleanup"] != .null
        let hasAfter = input["after"] != nil && input["after"] != .null
        if cleanup || hasAfter {
            let handle = input["handle"]?.trimmedString
            let fields = input["after"]?.objectValue
            let replace = handle != nil && input["verb"]?.trimmedString == "type" && input["mode"] != .string("append")
            let native = input["__sense_native_surface"] == .bool(true)
            var conflicts: [String] = []
            if native { conflicts.append("a native surface target") }
            if input["front"] == .bool(true), handle != nil || native || cleanup { conflicts.append("front:true") }
            if input["again"] == .bool(true), cleanup || input["after"]?.trimmedString == nil { conflicts.append("again:true") }
            if !conflicts.isEmpty {
                let condition = hasAfter ? (cleanup ? "after and cleanup" : "after") : "cleanup"
                let selection = handle == nil ? "" : " with a top-level handle"
                throw AutonomyGateError.toolDenied(reason: "\(condition)\(selection) cannot take \(conflicts.joined(separator: ", ")). Nothing was run.")
            }
            if cleanup, !replace || input["frame_id"]?.trimmedString == nil || !hasAfter {
                throw AutonomyGateError.toolDenied(reason: "cleanup needs one type/replace with handle, frame_id and after. Nothing was run.")
            }
            let handleAnswer = handle != nil && fields?["expect"] == .string("answer")
            let handleText = replace && (fields?["target"] == nil || fields?["target"]?.stringValue == handle)
            if !cleanup, let shown = input["after"]?.trimmedString {
                context.actAfter = MacFourVerbs.ActAfter(onWindow: shown, typed: [text].compactMap { $0 } + steps.compactMap(\.text))
            } else if !cleanup, !handleAnswer, !handleText {
                var frame: MacLookFrame?
                if fields?["target"] != nil {
                    var id = input["frame_id"]?.trimmedString ?? input["image"]?.trimmedString
                    if id == nil { id = await MacLookFrameStore.shared.latestFrameId(context: context) }
                    if let id { frame = await MacLookFrameStore.shared.frame(frameId: id, context: context) }
                }
                guard let fields, let after = MacFourVerbs.ActAfter(fields, frame: frame) else {
                    throw AutonomyGateError.toolDenied(reason: MacFourVerbs.ActAfter.guidance + " Nothing was run.")
                }
                context.actAfter = after
            }
        }
        return (input, context)
    }

    @concurrent private func actOnHandle(_ verbs: MacFourVerbs, input: [String: JSONValue], turn: Turn,
        context: MacOperationContext) async throws -> MacFourVerbsReply {
        let absent: [JSONValue?] = [nil, .null, .string("")]
        guard let handle = input["handle"]?.trimmedString,
              let frame = input["frame_id"]?.trimmedString ?? input["image"]?.trimmedString,
              let verb = MacActArgs.handleVerb(input["verb"]?.trimmedString, button: input["button"]),
              ["frame_id", "image"].allSatisfy({ absent.contains(input[$0]) || input[$0]?.trimmedString == frame }),
              ["at", "from", "steps", "to", "to_app", "seconds", "repeat", "interval", "holding"].allSatisfy({
                  input[$0] == nil || input[$0] == .null }),
              verb == "scroll" || ["direction", "scroll_amount"].allSatisfy({ input[$0] == nil || input[$0] == .null }) else {
            if input["handle"]?.trimmedString == nil {
                throw AutonomyGateError.toolDenied(reason: """
                    A frame_id rides with a handle or an image point, and this call had neither. A key's chord goes in target, a named \
                    control in target. Nothing was run.
                    """)
            }
            let given = { (key: String) in !absent.contains(input[key]) }
            let riders = ["at", "from", "steps", "to", "to_app", "seconds", "repeat", "interval", "holding"].filter(given)
                + (input["verb"]?.trimmedString == "scroll" ? [] : ["direction", "scroll_amount"].filter(given))
            let first: String
            if input["verb"]?.trimmedString == nil {
                first = "A handle act needs a verb, one of \(MacFourVerbs.selectionVerbs.joined(separator: ", "))."
            } else if MacActArgs.handleVerb(input["verb"]?.trimmedString, button: input["button"]) == nil {
                first = "verb \(input["verb"]?.trimmedString ?? "") does not take button \(input["button"]?.trimmedString ?? "that button") on a "
                    + "handle: for a right click use verb right_click (or click with button right); otherwise leave button out."
            } else if input["frame_id"]?.trimmedString == nil && input["image"]?.trimmedString == nil {
                first = "This handle has no frame_id and there is no look to read it on: read mac.look structured:true and use a handle it gives."
            } else if !riders.isEmpty {
                first = "A handle act cannot take \(riders.joined(separator: ", ")); leave \(riders.count == 1 ? "it" : "them") out."
            } else {
                first = "frame_id and image name different reads; give one."
            }
            throw AutonomyGateError.toolDenied(reason: first + """
                 A handle takes a verb, and for type its text; only scroll takes direction and scroll_amount; button right means right_click. \
                Nothing was run.
                """)
        }
        let mode = try MacActArgs.typeMode(input), direction = try MacActArgs.scrollDirection(input["direction"]), amount = try MacActArgs.scrollAmount(input["scroll_amount"])
        return await verbs.actSelection(verb: verb, handle: handle, frameID: frame,
            text: input["text"]?.stringValue, mode: mode, direction: direction, scrollAmount: amount, app: input["app"]?.trimmedString,
            front: input["front"] == .bool(true), after: context.actAfter == nil ? input["after"] : nil, cleanup: input["cleanup"], turn: turn, context: context)
    }

    private static func handlesOnLatestLook(_ input: [String: JSONValue], context: MacOperationContext) async -> [String: JSONValue] {
        guard input["handle"]?.trimmedString?.isEmpty == false,
              ["frame_id", "image"].allSatisfy({ input[$0] == nil || input[$0] == .null || input[$0] == .string("") }),
              input["__sense_native_surface"] != .bool(true),
              let latest = await MacLookFrameStore.shared.latestFrameId(context: context) else { return input }
        var input = input
        input["frame_id"] = .string(latest)
        return input
    }

    private func fourVerbResult(reply: MacFourVerbsReply, host: MacMotorCount, access: FullMacToolAccess, tool: String,
        input: [String: JSONValue]) throws -> JSONValue {
        var payload: [String: JSONValue] = ["ok": .bool(reply.ok)]
        if !reply.ok {
            let seen = (reply.detail["error"] == .string("after_predicate_mismatch") || reply.detail["error"] == .string("until_not_seen"))
                && (reply.detail["unverified_steps"]?.arrayValue ?? []).isEmpty && MacFourVerbs.inputWentOut(reply)
            payload["effects"] = .string(host.started == 0 || reply.detail["effects"] == .string("none") ? "none" : seen ? "occurred" : "unknown")
        }
        if !reply.ok, host.started == 0 { payload["execution"] = .string("not_run") }
        if !reply.ok, reply.detail["error"] == .string("accessibility_not_trusted") {
            payload["remedy"] = Repair.remedy(owner: "macOS \(MacFourVerbsReply.accessibilityGrantName) permission", nextCall: nil,
                tap: "System Settings > Privacy & Security > \(MacFourVerbsReply.accessibilityGrantName) > NativeAgent switch")
        }
        if let operationId = reply.detail["operationId"] { payload["operation_id"] = operationId }
        if let operationState = reply.detail["operationState"] { payload["operation_state"] = operationState }
        let agentDetail = reply.agentDetail
        if let verification = agentDetail["verification"] { payload["verification"] = verification }
        if reply.ok, reply.detail["status"] == .string("outcome_unknown"), reply.detail["execution"] == .string("executed") {
            payload["status"] = reply.detail["status"]
            payload["execution"] = reply.detail["execution"]
        }
        if let remedy = reply.detail["remedy"] { payload["remedy"] = remedy }
        if !reply.ok, case .string(let error)? = reply.detail["error"], error.hasPrefix("human_takeover:"),
           !access.fullMacActive || reply.detail["flow_settlement_error"] == nil {
            let app = input["app"]?.trimmedString
            payload["remedy"] = !access.fullMacActive
                ? Repair.why(owner: "Mac input handback", tap: "NativeAgent Mac chat > composer controls > Let [agent name] use the Mac")
                : .object([
                    "kind": .string("correct_arguments"),
                    "instruction": .string("The user took over, and the window may stand differently now. When they ask you to act again, look first with "
                        + "mac.look" + (app.map { " {app:\"\($0)\"}" } ?? "") + " and do only what is still missing."),
                ])
        }
        let detail: JSONValue? = agentDetail.isEmpty ? nil : .object(agentDetail)
        switch tool {
        case "screen":
            return try MacLook(text: reply.text, partial: reply.ok && reply.detail["partial"] == .bool(true) ? true : nil, detail: detail,
                senseProvenance: "raw view · existing screen reader").answer(status: nil, payload)
        case "act", "go": return try MacActed(came: reply.came.json.stringValue ?? reply.came.to.rawValue, text: reply.text, detail: detail).answer(status: nil, payload)
        default: return try MacSaid(text: reply.text, detail: detail).answer(status: nil, payload)
        }
    }

    @concurrent func impl_mac_control_tool(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue],
        surface: String) async throws -> JSONValue {
        let access = try await fullMacToolAccess(turn: turn, surface: surface)
        guard access.accessibilityAllowed else {
            if let need = macControlCategoryNeedEnvelope(invocation: invocation,
                categories: ["accessibility"], mode: Self.screenControlReadToolNames.contains(tool) ? .read : .write,
                why: "Screen control lets me read and control apps on your Mac."
            ) { return need }
            throw AutonomyGateError.toolDenied(
                reason: "Trust Full Mac Accessibility category is not active for \(tool)"
            )
        }
        let action = tool.hasPrefix("mac_") ? String(tool.dropFirst(4)) : tool
        let context = invocation.macContext(dataRoot: dataRoot)
        let impl = makeMacControl(policyProvider: TrustCenterMacControlPolicyProvider(admittedPolicy: access.macPolicy, dataRoot: dataRoot),
            auditDataRoot: dataRoot
        )
        if Self.fullMacAccessibilityInjectionToolNames.contains(tool) || Self.macMenuPressToolNames.contains(tool) {
            guard let capability = turn.injectionCapability
                ?? MacInjectionCapability.mint(
                    approvalID: "yolo-\(UUID().uuidString)",
                    action: action,
                    body: input
                ) else {
                throw AutonomyGateError.toolDenied(
                    reason: "injection_approval_missing: \(tool) could not mint a capability"
                )
            }
            let inject: @Sendable (MacOperationContext) async throws -> MacControlResult = { context in
                try await impl.dispatchApprovedInjection(action: action, body: input, capability: capability, turn: turn, context: context)
            }
            guard Self.macMenuPressToolNames.contains(tool) else { return try await inject(context).told(readContent: invocation.readContent) }
            let path: String = if case .array(let levels)? = input["path"] {
                levels.compactMap(\.stringValue).joined(separator: " › ")
            } else { input["path"]?.stringValue ?? "" }
            let verbs = MacFourVerbs(host: impl, supplementalSource: SwiftToolDispatcherFourVerbPerceptionSource(
                invocation: invocation, host: impl, liveScene: invocation[MacCallScene.self]))
            let (pressed, said) = try await verbs.pressingMenu(path, app: input["app"]?.trimmedString, turn: turn, context: context, press: inject)
            return pressed.told(readContent: invocation.readContent, text: said.text, screenAfter: said.detail["screen_after"], came: said.came)
        }
        var body = input
        if tool == "menu" { body["words"] = input["find"] }
        return try await impl.dispatch(action: action, body: body, turn: turn, context: context).told(readContent: invocation.readContent)
    }

    @concurrent func impl_mac_read_tool(turn: Turn, invocation: ChatToolInvocation,
        tool: String,
        input: [String: JSONValue],
        surface: String
    ) async throws -> JSONValue {
        guard tool == "read" else {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher: '\(tool)' has no Swift read implementation"
            )
        }
        let namedPath: String? = {
            guard case .string(let path)? = input["path"] else { return nil }
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()
        let access = try await fullMacToolAccess(turn: turn, surface: surface)
        guard access.accessibilityAllowed, namedPath == nil || access.fileOpsAllowed else {
            if let need = macControlCategoryNeedEnvelope(invocation: invocation,
                categories: ["accessibility"] + (namedPath == nil ? [] : ["file_ops"]), mode: .read,
                why: namedPath == nil ? "Screen control lets me read and control apps on your Mac."
                    : "Screen control and file access let me read the document you named on your Mac."
            ) { return need }
            throw AutonomyGateError.toolDenied(
                reason: !access.accessibilityAllowed
                    ? "Trust Full Mac Accessibility category is not active for \(tool)"
                    : "Trust Full Mac file access is not active for \(tool) with an explicit path; "
                    + "read what is on screen instead by calling it with no path"
            )
        }
        let impl = makeMacControl(policyProvider: TrustCenterMacControlPolicyProvider(admittedPolicy: access.macPolicy, dataRoot: dataRoot),
            auditDataRoot: dataRoot
        )
        let corner = namedPath.map { SenseCorner.fileKind(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
            ?? senseAppCorner(input) ?? SenseCorner.stream(id: "mac.read")
        var nativeReadSupported = true
        if let namedPath, case .unsupported = MacDocumentRead.kind(forPath: namedPath) { nativeReadSupported = false }
        var senseInput = input
        senseInput["__sense_reader"] = .string("read")
        return try await SenseDoor.read(corner: corner, address: namedPath, input: senseInput,
                scope: turn.verifiedSessionID ?? "",
                nativeCorner: .stream(id: "mac.read"),
                nativeReadSupported: nativeReadSupported,
                fileAlreadyReadable: namedPath.map { FileReadSourceMaterial.nativeReadSupported(path: $0) } ?? false,
                operation: invocation.senseOperation(turn: turn),
                raw: { operation in
                    let invocation = invocation.serving(sense: operation)
                    return try await impl.dispatch(action: "read", body: input, turn: turn,
                        context: invocation.macContext(dataRoot: self.dataRoot)).told(readContent: invocation.readContent)
                },
                material: { raw, operation in
                    if let namedPath {
                        try ExistingCornersSourceProvider.requireDocumentFileMaterial(raw)
                        let path = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(
                            namedPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))).path
                        guard MacControlSensitivePathFence.reason(forPath: path) == nil else {
                            throw SenseFailure(code: "source_unavailable", message: "This document is inside a protected path.")
                        }
                        let attributes = try FileManager.default.attributesOfItem(atPath: path)
                        return .file(path: path, bytes: (attributes[.size] as? NSNumber)?.intValue ?? 0)
                    }
                    if case .app(let bundle) = corner {
                        let tree = try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.serving(sense: operation), tool: "screen",
                            input: ["app": .string(bundle), "raw": .bool(true), "__sense_app_material": .bool(true)], surface: surface)
                        return .accessibility(tree)
                    }
                    return try Self.senseTextMaterial(raw)
                })
    }

}
