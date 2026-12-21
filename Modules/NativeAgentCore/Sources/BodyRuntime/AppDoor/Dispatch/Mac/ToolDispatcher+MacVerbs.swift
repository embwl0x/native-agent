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
// Blueprint: | `ToolDispatcher+MacVerbs.swift` | Execute the four admitted Mac verbs; an act's after is admitted as before, plus a plain text one judged on the act's window and quoted as the typed text when it holds text the call types; a step's until and within are admitted only together and a wait step is verb wait only; an act's deadline grows by the waits its steps declare; effects occurred only when input left the hand; a look or one named act may name one of the app's windows by title |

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
        do {
            return try await verbs().watch(request, dataRoot: dataRoot, hands: hands ? verbs : nil,
                                           turn: turn, context: invocation.macContext(dataRoot: dataRoot),
                                           authority: { try await self.fullMacToolAccess(turn: turn, surface: surface).accessibilityAllowed })
        } catch {
            let failure = SenseFailure(error)
            if turn.act == nil, case .object(let remedy)? = failure.remedy,
               remedy["kind"] == .string("repair"), case .string(let owner)? = remedy["owner"] {
                let tap: String? = if case .string(let value)? = remedy["tap"] { value } else { nil }
                RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .act, operation: "screen.watch:" + owner,
                    owner: owner, words: failure.message, nextCall: remedy["next_call"].flatMap { try? $0.serialize(pretty: false) }, tap: tap)
            }
            throw error
        }
    }

    static func unwrappingScreenAddress(_ input: [String: JSONValue]) -> [String: JSONValue] {
        MacAppActGate.unwrappingScreenAddress(input)
    }

    @concurrent func impl_mac_four_verbs_tool(turn: Turn, invocation: ChatToolInvocation,
        tool: String,
        input: [String: JSONValue],
        surface: String
    ) async throws -> JSONValue {
        if invocation.waitDeadline == nil, ["act", "screen"].contains(tool) {
            do {
                let base = Double(MacControl.operationTimeoutSeconds(action: tool, body: input))
                return try await OperationWaitBudget.withDeadline(
                    seconds: tool == "act" ? max(base, min(base + Self.declaredWaitSeconds(input), 180)) : base,
                    budget: .init(deadline: invocation.waitDeadline)
                ) { budget in
                    try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.with(\.waitDeadline, budget.deadline), tool: tool, input: input,
                        surface: surface)
                }
            } catch is OperationWaitBudget.Exceeded {
                return MacControl.deadlineResult(action: tool).toJSON(readContent: invocation.readContent)
            }
        }
        if invocation.observationMode != .passive,
           input["__sense_app_observation"] == .bool(true) || invocation.passiveObservation {
            return try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.with(\.observationMode, .passive), tool: tool, input: input,
                surface: surface)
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
        var context = invocation.macContext(dataRoot: dataRoot)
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
            if let authority = turn.macForegroundAuthority {
                context.foregroundRestoreHost = {
                    let current = try await fullMacToolAccess(turn: authority, surface: surface)
                    guard current.accessibilityAllowed else {
                        throw AutonomyGateError.toolDenied(reason: "Trust Full Mac Accessibility no longer permits foreground restoration.")
                    }
                    return makeMacControl(policyProvider: TrustCenterMacControlPolicyProvider(admittedPolicy: current.macPolicy, dataRoot: dataRoot),
                                          auditDataRoot: dataRoot)
                }
            }
            let acted = try await fourVerbAct(verbs: verbs, input: input, turn: turn, context: context)
            let settled = await MacFourVerbs.establishingWhereInputWentOut(verbs.returningHeldFront(withPixels(acted), turn: turn))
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
            let went = await verbs.go(name, front: input["front"] == .bool(true), turn: turn, context: context)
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
            catch {
                RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .run, operation: "mac.recorded_windows", owner: "Mac body field",
                    words: "The Mac operation returned, but its window could not be recorded: \(error.localizedDescription).",
                    tap: "Repair the body's recent window record; do not repeat the Mac operation.")
            }
        }
        return fourVerbResult(reply: reply, host: host, access: access, tool: tool, input: input)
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
                return try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.serving(sense: operation), tool: tool, input: input
                    .merging(["structured": .bool(true)]) { _, new in new },
                surface: surface) },
            material: { raw, operation in
                _ = try Self.senseTextMaterial(raw)
                let materialInput = input.merging(["app": .string(bundle), "__sense_app_material": .bool(true)]) { _, new in new }
                return .accessibility(try await self.impl_mac_four_verbs_tool(turn: turn, invocation: invocation.serving(sense: operation),
                    tool: "screen", input: materialInput, surface: surface))
            })
    }

    @concurrent private func fourVerbAct(verbs: MacFourVerbs, input given: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws
        -> MacFourVerbsReply {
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
                let typed = [input["text"]?.stringValue] + (input["steps"]?.arrayValue ?? []).map { $0.objectValue?["text"]?.stringValue }
                context.actAfter = MacFourVerbs.ActAfter(onWindow: shown, typed: typed.compactMap { $0 })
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
                mode: try typeMode(input), turn: turn, context: context)
        }
        let steps: [MacActStep]
        if case .array(let rawSteps)? = input["steps"] {
            steps = try rawSteps.enumerated().map { try parseStep($0.element, index: $0.offset, input: input) }
        }
        else { steps = [] }
        let window = input["window"]?.trimmedString
        if window != nil, !steps.isEmpty {
            throw AutonomyGateError.toolDenied(reason: "window takes one named act, not steps; steps act in the window in front. Nothing was run.")
        }
        let moveTo = input["verb"]?.trimmedString == "move" && input["at"] == nil && input["from"] == nil ? input["to"] : nil
        let place = try imagePoint(input["at"] ?? input["from"] ?? moveTo).map {
            MacImagePlace(image: input["frame_id"]?.trimmedString ?? input["image"]?.trimmedString,
                at: $0, to: try moveTo == nil ? imagePoint(input["to"]) : nil)
        }
        let absent: [JSONValue?] = [nil, .null, .string("")]
        let hasText = text?.isEmpty == false
        let focusType = input["verb"]?.trimmedString == "type" && input["target"]?.trimmedString == nil && input["handle"]?.trimmedString == nil
            && place == nil && steps.isEmpty && hasText
        if !absent.contains(input["handle"]) || place == nil && steps.isEmpty && input["target"]?.trimmedString == nil
            && !focusType && context.actAfter?.frame == nil && ["frame_id", "image"].contains(where: { !absent.contains(input[$0]) }) {
            guard let handle = input["handle"]?.trimmedString,
                  let frame = input["frame_id"]?.trimmedString ?? input["image"]?.trimmedString,
                  let verb = Self.handleVerb(input["verb"]?.trimmedString, button: input["button"]),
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
                } else if Self.handleVerb(input["verb"]?.trimmedString, button: input["button"]) == nil {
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
            let mode = try typeMode(input), direction = try scrollDirection(input["direction"]), amount = try scrollAmount(input["scroll_amount"])
            let reply = await verbs.actSelection(verb: verb, handle: handle, frameID: frame,
                text: text, mode: mode, direction: direction, scrollAmount: amount, app: input["app"]?.trimmedString,
                after: context.actAfter == nil ? input["after"] : nil, cleanup: input["cleanup"], turn: turn, context: context)
            guard reply.detail["error"] == .string("needs_front"), !MacFourVerbs.outcomeUnknown(reply),
                  absent.contains(input["after"]), absent.contains(input["cleanup"]),
                  input["front"] == .bool(true) || PersonOnlyWindows.isShowing,
                  let fresh = await MacLookFrameStore.shared.latestFrameId(context: context),
                  let app = await MacLookFrameStore.shared.frame(frameId: fresh, context: context)?.appName else { return reply }
            return await verbs.act(verb: "", target: "", app: app, front: true,
                steps: [MacActStep(verb: verb, target: "", text: text, mode: mode, handle: handle, frameID: fresh, direction: direction,
                                   scrollAmount: amount)],
                again: false, turn: turn, context: context)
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
            return await verbs.act(verb: "", target: "", app: input["app"]?.trimmedString,
                                    front: input["front"] == .bool(true), steps: steps, again: input["again"] == .bool(true), turn: turn, context: context)
        }
        let focusTarget: (String) -> String? = { verb in
            if ["key", "press"].contains(verb) { return input["text"]?.trimmedString }
            if verb == "type" && hasText || MacFourVerbs.isScrollVerb(verb) { return "" }
            return nil
        }
        guard let verb = input["verb"]?.trimmedString else {
            throw AutonomyGateError.toolDenied(reason: "act needs a `verb` — say what to do (click, type, move, drag, scroll, key)")
        }
        guard let target = place != nil ? "" : input["target"]?.trimmedString ?? focusTarget(verb) else {
            throw AutonomyGateError.toolDenied(
                reason: "act \(verb) needs a `target` (the name of the thing) or a point (`at`: {x, y}; a drag also takes `to`)"
            )
        }
        let direction = verb == "scroll" ? try scrollDirection(input["direction"]) : nil
        let button = try mouseButton(input)
        let amount = try scrollAmount(input["scroll_amount"])
        return await verbs.act(
            verb: direction.map { "scroll \($0)" } ?? verb,
            target: target,
            text: text,
            mode: try typeMode(input),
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
            app: input["app"]?.trimmedString ?? MacImageFrames.app(at: boundPlace, turn: turn),
            window: window,
            front: input["front"] == .bool(true),
            place: boundPlace, turn: turn, context: context
        )
    }

    static func declaredWaitSeconds(_ input: [String: JSONValue]) -> Double {
        guard case .array(let steps)? = input["steps"] else { return 0 }
        return steps.reduce(0) { total, raw in
            guard case .object(let step) = raw,
                  step["verb"]?.trimmedString?.lowercased() == "wait" || step["until"]?.trimmedString != nil else { return total }
            let asked = step["within"]?.doubleValue ?? MacFourVerbs.stepWaitSeconds
            return total + (asked.isFinite ? min(max(asked, 0), MacFourVerbs.stepWaitLimitSeconds) : MacFourVerbs.stepWaitSeconds)
        }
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

    private func scrollDirection(_ raw: JSONValue?) throws -> String? {
        guard let raw, raw != .null else { return nil }
        guard let value = raw.trimmedString, MacActScrollDirection(rawValue: value) != nil else {
            throw AutonomyGateError.toolDenied(reason: "scroll direction must be up, down, left or right")
        }
        return value
    }

    private func scrollAmount(_ raw: JSONValue?) throws -> Int? {
        guard let raw, raw != .null else { return nil }
        guard let value = raw.exactIntegerValue, (0...MacScrollEvent.maxLines).contains(value) else {
            throw AutonomyGateError.toolDenied(reason: "scroll_amount is a whole number of lines up to \(MacScrollEvent.maxLines); 0 means default")
        }
        return value
    }

    static func handleVerb(_ verb: String?, button: JSONValue?) -> String? {
        guard let verb else { return nil }
        switch button {
        case nil, .null?, .string("")?, .string("auto")?: return verb
        case .string("left")?: return ["click", "press"].contains(verb) ? verb : nil
        case .string("right")?: return ["click", "press", "right_click"].contains(verb) ? "right_click" : nil
        default: return nil
        }
    }
    private func mouseButton(_ fields: [String: JSONValue]) throws -> String? {
        let button = fields["button"]?.trimmedString
        if let raw = fields["button"], raw != .null, button == nil {
            throw AutonomyGateError.toolDenied(reason: "act button must be the string auto, left or right")
        }
        return button
    }
    private func typeMode(_ fields: [String: JSONValue]) throws -> MacTypeMode {
        guard let raw = fields["mode"], raw != .null, raw != .string("") else { return .replace }
        guard case .string(let value) = raw, let mode = MacTypeMode(rawValue: value),
              mode == .replace || fields["verb"] == .string("type") else {
            throw AutonomyGateError.toolDenied(reason: "act mode must be replace (default) or append; append requires type")
        }
        return mode
    }
    private func imagePoint(_ value: JSONValue?) throws -> MacPointerPosition? {
        guard case .object(let point)? = value else { return nil }
        guard let x = point["x"]?.doubleValue, let y = point["y"]?.doubleValue, let position = MacPointerPosition(x: x, y: y) else {
            throw AutonomyGateError.toolDenied(reason: "a point is {x, y} in pixels of the image it was read from; nothing was run")
        }
        return position
    }
    private func parseStep(_ raw: JSONValue, index: Int, input: [String: JSONValue]) throws -> MacActStep {
        switch raw {
        case .string(let name) where !name.trimmingCharacters(in: .whitespaces).isEmpty:
            return MacActStep(verb: "press", target: name)
        case .object(let rawStep):
            guard ["after", "cleanup"].allSatisfy({ rawStep[$0] == nil || rawStep[$0] == .null }) else {
                throw AutonomyGateError.toolDenied(reason: "Declare after once on the whole act. Cleanup requires a standalone exact type/replace.")
            }
            let until = rawStep["until"]?.trimmedString
            let within = rawStep["within"]?.doubleValue.flatMap { $0.isFinite ? max($0, 0) : nil }
            guard until != nil || [rawStep["until"], rawStep["within"]].allSatisfy({ $0 == nil || $0 == .null }) else {
                throw AutonomyGateError.toolDenied(reason: """
                    Step \(index + 1): until names the text to wait for and cannot be blank, and within goes only beside it. No step ran.
                    """)
            }
            if rawStep["verb"]?.trimmedString?.lowercased() == "wait" {
                guard let until, rawStep.allSatisfy({ ["verb", "until", "within"].contains($0.key) || $0.value == .null }) else {
                    throw AutonomyGateError.toolDenied(reason: """
                        Step \(index + 1) {verb:"wait"} is {verb:"wait", until:"<text>", within?} and nothing else: it waits for that \
                        text on the window. A pause with nothing to see is mac.wait {seconds} after this act. No step ran.
                        """)
                }
                return MacActStep(verb: "wait", target: "", until: until, within: within)
            }
            let mode = try typeMode(rawStep)
            let holding = rawStep["holding"]?.trimmedString
            let button = try mouseButton(rawStep)
            let step = rawStep.filter { $0.value != .string("") && $0.value != .null }
            guard case .string(let rawVerb)? = step["verb"] else { break }
            let verb = step["handle"] == nil ? rawVerb : Self.handleVerb(rawVerb, button: step["button"]) ?? rawVerb
            let at = try imagePoint(step["at"] ?? step["from"])
            var image = input["frame_id"]?.trimmedString ?? input["image"]?.trimmedString
            if case .string(let id)? = step["frame_id"] ?? step["image"] { image = id }
            var text: String?
            if case .string(let value)? = step["text"] ?? step["value"], !value.isEmpty { text = value }
            if let rawHandle = step["handle"] {
                guard case .string(let handle) = rawHandle, !handle.isEmpty,
                      ["frame_id", "image"].allSatisfy({ step[$0] == nil || step[$0] == image.map(JSONValue.string) }),
                      MacFourVerbs.selectionVerbs.contains(verb),
                      Self.handleVerb(rawVerb, button: step["button"]) != nil,
                      ["target", "at", "from", "holding"].allSatisfy({ step[$0] == nil }),
                      verb == "scroll" || ["direction", "to", "scroll_amount"].allSatisfy({ step[$0] == nil }) else {
                    throw AutonomyGateError.toolDenied(reason: """
                        A handle step takes one of \(MacFourVerbs.selectionVerbs.joined(separator: ", ")), and for type its text; only scroll \
                        takes direction (or to) and scroll_amount. A name, point, held key or a button other than right (which means \
                        right_click) cannot ride with a handle. No step ran.
                        """)
                }
                let direction = try scrollDirection(step["direction"])
                let toDirection = try scrollDirection(step["to"])
                if let direction, let toDirection, direction != toDirection {
                    throw AutonomyGateError.toolDenied(reason: "A handle scroll step's direction and to must agree. No step ran.")
                }
                return MacActStep(verb: verb, target: "", text: text, mode: mode, handle: handle, frameID: image,
                    direction: direction ?? toDirection, scrollAmount: try scrollAmount(step["scroll_amount"]), until: until, within: within)
            }
            guard ["frame_id", "image"].allSatisfy({ key in
                step[key] == nil || at != nil && step[key] == image.map(JSONValue.string)
            }) else {
                throw AutonomyGateError.toolDenied(reason: "A screen reference requires a handle or an image point; nothing was run")
            }
            if let at {
                return MacActStep(verb: verb, target: "", text: text, mode: mode, place: MacImagePlace(image: image, at: at,
                    to: try imagePoint(step["to"])),
                                  holding: holding, button: button, until: until, within: within)
            }
            if step["target"] == nil, verb == "type", text != nil {
                guard mode == .replace else {
                    throw AutonomyGateError.toolDenied(reason: "append requires a named text target; nothing was run")
                }
                return MacActStep(verb: verb, target: "", text: text, mode: mode, holding: holding, button: button, until: until, within: within)
            }
            let isScroll = MacFourVerbs.isScrollVerb(verb)
            let direction = isScroll ? try scrollDirection(step["direction"]) : nil
            let amount = isScroll ? try scrollAmount(step["scroll_amount"]) : nil
            if step["target"] == nil, isScroll {
                return MacActStep(verb: verb, target: "", holding: holding, button: button, direction: direction, scrollAmount: amount,
                    until: until, within: within)
            }
            guard case .string(let target)? = step["target"]
                    ?? (["key", "press"].contains(verb) ? text.map(JSONValue.string) : nil),
                  !target.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            var to: String?
            if case .string(let destination)? = step["to"] { to = destination }
            return MacActStep(verb: verb, target: target, text: text, mode: mode, to: to, holding: holding, button: button,
                direction: direction, scrollAmount: amount, until: until, within: within)
        default: break
        }
        throw AutonomyGateError.toolDenied(reason: Self.stepRefusal(raw, number: index + 1))
    }

    static func stepRefusal(_ raw: JSONValue, number: Int) -> String {
        let forms = "A step is a name (\"9\"), {verb, target, text?}, {verb, handle, frame_id?}, {verb, at:{x,y}}, {verb:\"drag\", from:{x,y}, to:{x,y}} "
            + "or {verb:\"wait\", until:\"<text>\"}; any step may add until. "
            + "No step ran."
        let verbs = "A step's verb is one of \(MacFourVerbs.actionVerbs.joined(separator: ", ")), or wait. No step ran."
        if case .string = raw { return "Step \(number) is an empty name. " + forms }
        guard case .object(let step) = raw else { return "Step \(number) is neither a name nor an object. " + forms }
        guard let verb = step["verb"]?.trimmedString else { return "Step \(number) has no verb. " + forms }
        let shown = "Step \(number) {verb:\"\(verb)\"}"
        if ["sleep", "pause", "delay"].contains(verb.lowercased()) {
            return shown + " is not a step: a step that waits for text is {verb:\"wait\", until:\"<text>\"}, and a pause with nothing "
                + "to see is mac.wait {seconds} after this act. " + verbs
        }
        if let target = step["target"], target != .null, target.stringValue == nil {
            return shown + ": target is the name as text; for a control from a look give handle and frame_id instead. " + forms
        }
        if ["key", "press"].contains(verb) {
            return shown + " has no key: put the key or chord (return, cmd+s) in target or text. " + forms
        }
        return shown + " has no target: give target (the name as the screen shows it), a handle, or at:{x,y}. " + verbs
    }

    private func fourVerbResult(reply: MacFourVerbsReply, host: MacMotorCount, access: FullMacToolAccess, tool: String,
        input: [String: JSONValue]) -> JSONValue {
        var payload: [String: JSONValue] = [
            "ok": .bool(reply.ok),
            "text": .string(reply.text),
        ]
        if !reply.ok {
            let seen = (reply.detail["error"] == .string("after_predicate_mismatch") || reply.detail["error"] == .string("until_not_seen"))
                && (reply.detail["unverified_steps"]?.arrayValue ?? []).isEmpty && MacFourVerbs.inputWentOut(reply)
            payload["effects"] = .string(host.started == 0 || reply.detail["effects"] == .string("none") ? "none" : seen ? "occurred" : "unknown")
        }
        if !reply.ok, host.started == 0 { payload["execution"] = .string("not_run") }
        if !reply.ok, reply.detail["error"] == .string("accessibility_not_trusted") {
            payload["remedy"] = Repair.remedy(owner: "macOS Accessibility permission", nextCall: nil,
                tap: "System Settings > Privacy & Security > Accessibility > NativeAgent switch")
        }
        if let operationId = reply.detail["operationId"] { payload["operationId"] = operationId }
        if let operationState = reply.detail["operationState"] { payload["operationState"] = operationState }
        if let verification = reply.agentDetail["verification"] { payload["verification"] = verification }
        if reply.ok, reply.detail["verification"] == .string("unverified"),
           tool == "act" || reply.detail["menu_path"] != nil {
            payload["message"] = reply.detail["message"]
        }
        if reply.ok, reply.detail["status"] == .string("outcome_unknown"), reply.detail["execution"] == .string("executed") {
            payload["status"] = reply.detail["status"]
            payload["execution"] = reply.detail["execution"]
        }
        if let remedy = reply.detail["remedy"] { payload["remedy"] = remedy }
        if !reply.ok, case .string(let error)? = reply.detail["error"], error.hasPrefix("human_takeover:"),
           !access.fullMacActive || reply.detail["flow_settlement_error"] == nil {
            var resume = input
            if reply.detail["flow_cleanup_error"] != nil { resume["again"] = nil }
            let expects = input["after"]?.stringValue != nil
                || (input["steps"]?.arrayValue ?? []).contains { ($0.objectValue?["until"] ?? .null) != .null }
            payload["remedy"] = !access.fullMacActive
                ? Repair.why(owner: "Mac input handback", tap: "NativeAgent Mac chat > composer controls > Let [agent name] use the Mac")
                : expects ? .object([
                    "kind": .string("correct_arguments"),
                    "instruction": .string("The user took over. When they ask you to act again, send the original call again to reacquire control under Full Mac."),
                ]) : .object([
                    "kind": .string("correct_arguments"),
                    "instruction": .string("The user took over. When they ask you to act again, repeat this call to reacquire control under Full Mac."),
                    "next_call": .object(["tool": .string("app"), "input": .object([
                        "action": .string(ToolNameAliases.appAction(tool) ?? tool),
                        "args": .object(resume),
                    ])]),
                ])
        }
        if !reply.agentDetail.isEmpty { payload["detail"] = .object(reply.agentDetail) }
        if tool == "screen" { payload["sense_provenance"] = .string("raw view · existing screen reader") }
        if tool == "screen", reply.ok, reply.detail["partial"] == .bool(true) { payload["partial"] = .bool(true) }
        return .object(payload)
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
            let result = try await impl.dispatchApprovedInjection(
                action: action,
                body: input,
                capability: capability, turn: turn, context: context
            )
            guard Self.macMenuPressToolNames.contains(tool) else { return result.toJSON(readContent: invocation.readContent) }
            let path: String = if case .array(let levels)? = input["path"] {
                levels.compactMap(\.stringValue).joined(separator: " › ")
            } else { input["path"]?.stringValue ?? "" }
            let pressedApp = result.output.objectValue?["app"]?.objectValue
            let verbs = MacFourVerbs(host: impl, supplementalSource: SwiftToolDispatcherFourVerbPerceptionSource(
                invocation: invocation, host: impl, liveScene: invocation[MacCallScene.self]))
            let said = await verbs.pressedMenu(result, path: path, app: pressedApp?["bundle_id"]?.stringValue ?? pressedApp?["name"]?.stringValue,
                screen: "", turn: turn, context: context)
            return result.toJSON(readContent: invocation.readContent, text: said.text, screenAfter: said.detail["screen_after"])
        }
        var body = input
        if tool == "menu" { body["words"] = input["find"] }
        return try await impl.dispatch(action: action, body: body, turn: turn, context: context).toJSON(readContent: invocation.readContent)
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
        let context = invocation.macContext(dataRoot: dataRoot)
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
                        context: invocation.macContext(dataRoot: self.dataRoot)).toJSON(readContent: invocation.readContent)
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
