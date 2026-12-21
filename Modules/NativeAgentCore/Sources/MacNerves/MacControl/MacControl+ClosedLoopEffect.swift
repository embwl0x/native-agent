import Foundation
import NativeAgentShared
import NativeAgentCore
import DeskCore
import PersistenceCore
import AppKit
import ApplicationServices
import CoreGraphics
import UserNotifications
import SenseCore
// Blueprint: | `MacControl+ClosedLoopEffect.swift` | `MacControl`: `actEffectBaseline`, `installActObserver`, `actuateAct`, `settleActEffect`, `cleanupActText`, `composeActReceipt`, `reportActWithoutFrame`, `reportActFreshFrame` (baseline, observer, one forward actuation, event-paced verdict, and a text restore through ordinary act dispatch and receipt settlement) |

extension MacControl {
    func actEffectBaseline(_ body: [String: JSONValue], started: Date, frame: MacLookFrame, framePid: Int32, actWindow: MacAXWindowRef,
                           identityLimits: MacAXLimits, identityRead: MacAXRead, identityScoped: MacAXRead,
                           identityPercept: MacLookPercept) -> (effectAffordanceCap: Int, effectBefore: MacLookFrame) {
        let effectAffordanceCap = body["max_affordances"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacPerceptionCompiler.maxAffordances
        let effectPercept = frame.completeWindow ? identityPercept : MacPerceptionCompiler.compile(snapshot: identityScoped.snapshot,
            secretContext: MacScreenViewTextRedaction.nodeSecretContext(identityScoped.snapshot.nodes),
            app: identityScoped.app, windowTitle: identityScoped.rootTitle, focusPath: identityScoped.focusPath,
            maxAffordances: effectAffordanceCap)
        let effectBefore = MacLookFrame(frameId: frame.frameId, capturedAt: started,
            appName: frame.appName, bundleId: frame.bundleId, windowTitle: identityRead.rootTitle,
            entries: MacLookFrame.entries(from: effectPercept), pid: framePid,
            focusHandle: effectPercept.focus?.handle, hasModal: effectPercept.modal != nil,
            modalPath: effectPercept.modal?.path, readouts: MacLookFrame.readoutRecords(from: effectPercept),
            windowIdentity: actWindow.identity,
            caps: MacPerceptionCompiler.comparisonCaps(for: effectPercept,
                maxAffordances: frame.completeWindow ? nil : effectAffordanceCap, maxNodes: frame.completeWindow ? nil : identityLimits.maxNodes,
                maxDepth: frame.completeWindow ? nil : identityLimits.maxDepth), completeWindow: frame.completeWindow)
        return (effectAffordanceCap, effectBefore)
    }

    func installActObserver(_ loop: MacClosedLoopAct) -> MacControlResult? {
        let collector = loop.collector
        loop.observation = effectObserverSource.install(
                pid: loop.framePid,
                kinds: MacActClosedLoop.notificationKinds,
                onNotification: { [collector] notification in collector.record(notification) }
        )
        loop.observerInstalled = loop.observation != nil
        guard loop.observerInstalled else {
            return injectionRefusal(
                action: "act",
                error: "observer_unavailable",
                status: 409,
                extra: [
                    "effects": .string("none"),
                    "handle": .string(loop.handle),
                    "pid": .int(Int64(loop.framePid)),
                    "guidance": .string(
                        "no accessibility notification could be subscribed on that app, so the effect "
                        + "of this action could not be observed — NOTHING WAS ACTED ON. Check that the app "
                        + "is still running and try mac.look again."
                    ),
                ]
            )
        }
        return nil
    }

    func actuateAct(_ loop: MacClosedLoopAct, turn: Turn, context: MacOperationContext) async -> MacActPerformed? {
        let start = handInputCounts(context: context)
        var performed: MacActPerformed?
        let heldEffect: MacActClosedLoop.DeclaredEffect?
        switch loop.verb {
        case .focus: heldEffect = .focus
        case .select: heldEffect = .selected
        case .type where loop.typeMode == .replace && loop.placement == nil
            && turn.macContinuation?.isPending != true
            && MacActClosedLoop.replacesTextValue(role: loop.target.role)
            && (!loop.background || loop.body["keystrokes"] != .bool(true)): heldEffect = .text(loop.text)
        default: heldEffect = nil
        }
        let held = heldEffect.map {
            MacActClosedLoop.verify($0, value: loop.target.value,
                selected: loop.identityScoped.snapshot.nodes.first { $0.path == loop.live.path }?.attributes.selected,
                focused: accessibilityActSource(context: context).isFocusedElement(loop.target, pid: loop.framePid, context: context)
                    && accessibilityActSource(context: context).focusedWindow(pid: loop.framePid, context: context)?.handle == loop.actWindow.handle)
        }
        if held?.status == "acted" {
            performed = MacActPerformed(ok: true, method: "already_held", requestedAction: loop.verb.rawValue,
                target: loop.target, postState: loop.target, actedHandle: loop.handle,
                extra: ["already_held": .bool(true), "posted_events": .int(0)], expectedText: loop.verb == .type ? loop.text : nil)
        } else if let placement = loop.placement {
            performed = await placeInSavePanel(placement, target: loop.target, window: loop.actWindow, pid: loop.framePid,
                                              handle: loop.handle, frontBefore: loop.frontBefore, turn: turn, context: context)
        } else { performed = await performAct(
            body: loop.body, verb: loop.verb,
            handle: loop.handle,
            entry: loop.entry,
            frame: loop.effectBefore,
            capturedWindow: loop.frame.windowIdentity?.nativeWindow,
            framePid: loop.framePid,
            actWindow: loop.actWindow,
            target: loop.target,
            text: loop.text,
            typeMode: loop.typeMode,
            direction: loop.direction,
            scrollAmount: loop.scrollAmount,
            background: loop.background,
            keystrokes: loop.body["keystrokes"] == .bool(true)
        , turn: turn, context: context.with(\.sightedHandWindow, loop.frame.windowIdentity)) }
        if context.driver != nil {
            let end = handInputCounts(context: context)
            performed?.extra["posted_events"] = .int(Int64(end.posted - start.posted))
            performed?.extra["recovery_events_emitted"] = .int(Int64(end.recovery - start.recovery))
        }
        await screenViewStore.invalidate()
        return performed
    }

    func actMechanismRefusal(_ loop: MacClosedLoopAct) -> MacControlResult {
        return injectionRefusal(
            action: "act",
            error: loop.verb == .dismiss ? "no_dismiss_target" : "verb_not_supported_on_element",
            status: 409,
            extra: [
                "verb": .string(loop.verb.rawValue),
                "handle": .string(loop.handle),
                "element": .object([
                    "role": .string(loop.target.role),
                    "actions": .array(loop.target.actions.map { .string($0) }),
                ]),
                "guidance": .string(
                    loop.verb == .dismiss
                        ? "no modal with a Cancel/Close/Dismiss/Done/OK button in this frame, and the "
                            + "element advertises no AXCancel — look again, or act on a specific handle"
                        : "this element exposes no mechanism for that verb"
                ),
            ]
        )
    }

    func settleActEffect(_ loop: MacClosedLoopAct, performed: MacActPerformed, textBeforeInput: String?, performedAt: Date, turn: Turn,
                         context: MacOperationContext) async -> (signals: MacWaitSignals, effectWaitMs: Int, limits: MacAXLimits) {
        let navigationVerb = MacActClosedLoop.navigationVerbs.contains(loop.verb)
        let effectWaitMs = navigationVerb && loop.body["wait_ms"]?.integerValue.flatMap(Int.init(exactly:)) == nil
            && loop.body["after"]?.objectValue?["within_ms"] == nil
            ? MacActClosedLoop.clampedWaitMs(MacActClosedLoop.navigationWaitMs)
            : loop.waitMs
        let limits = Self.axLimits(from: loop.body)
        let declaration: MacActClosedLoop.DeclaredEffect
        switch loop.verb {
        case .hover: declaration = .pointer
        case .type: declaration = loop.placement.map { .placement($0, performed.extra["directory_url_after"]?.stringValue) } ?? .text(performed.expectedText)
        case .focus: declaration = .focus
        case .select: declaration = .selected
        case .toggle:
            declaration = .state(["0": "1", "1": "0", "off": "on", "on": "off",
                                  "true": "false", "false": "true"][performed.target.value ?? ""])
        case .dismiss: declaration = .dismissed
        case .scroll:
            let areas = Set(loop.identityScoped.snapshot.nodes.filter { $0.attributes.role == "AXScrollArea" }.map(\.path))
            let owner = { (path: [Int]) -> [Int]? in
                stride(from: path.count, through: 0, by: -1).lazy.map { Array(path.prefix($0)) }.first(where: { areas.contains($0) })
            }
            let requested = owner(loop.live.path)
            let target = loop.live.path
            declaration = .scroll(owned: { path in
                requested.map { owner(path) == $0 } ?? (owner(path) == nil && path.starts(with: target))
            }, paths: loop.effectBefore.entries.mapValues(\.path))
        default: declaration = .surface(loop.verb == .open ? loop.entry.label : nil)
        }
        let actedEntry = loop.entry
        let actedPath = loop.effectBefore.entries[performed.actedHandle]?.path
        let source = accessibilitySource(context: context) as? SystemMacAXElementSource
        let ancestors = loop.verb == .dismiss ? loop.identityScoped.snapshot.nodes.filter { actedPath?.starts(with: $0.path) == true } : []
        let dismissAncestors = ancestors.compactMap { node in
            node.element.flatMap { source?.element($0) }.map(MacAXNativeElementIdentity.init(element:))
        }
        func verdict(_ diff: MacActClosedLoop.EffectDiff?, selected: Bool?, read: MacAXRead?, seen: MacWindowSurface?) -> MacActClosedLoop.ActClassification {
            let entry = actedEntry
            if loop.verb == .type, performed.method == "ax_set_value",
               let before = performed.textBeforeWrite, before != performed.expectedText,
               loop.settledTarget?.value == before {
                return MacActClosedLoop.ActClassification(status: "acted_unobserved",
                    reason: "text_write_unverified",
                    note: "AX acknowledged the text write, but the value reads unchanged. Inspect the readback before another write.")
            }
            return MacActClosedLoop.verify(declaration,
                value: loop.settledTarget?.value,
                valueBefore: performed.textBeforeWrite ?? textBeforeInput ?? (loop.verb == .click ? performed.target.value : nil),
                selected: selected,
                focused: accessibilityActSource(context: context).focusedElement(pid: loop.framePid, context: context).flatMap { _ in
                    accessibilityActSource(context: context).focusedWindow(pid: loop.framePid, context: context).map {
                        accessibilityActSource(context: context).isFocusedElement(performed.target, pid: loop.framePid, context: context) && $0.handle == loop.actWindow
                            .handle
                    }
                },
                surfaceChanged: MacWindowSurface.newWindow(loop.framePid, since: loop.listed, known: loop.actWindows, context: context),
                dismissed: loop.effectBefore.hasModal ? nil
                    : accessibilityActSource(context: context).windowPresence(loop.actWindow, context: context).map { !$0 },
                processGone: accessibilitySource(context: context).appInfo(pid: loop.framePid) == nil,
                transition: loop.surface?.change(context: context, observed: seen) { loop.verb != .dismiss || dismissAncestors.contains($0) }, diff: diff,
                pointerOnTarget: accessibilityActSource(context: context).reread(performed.target, context: context)?.frame.flatMap { frame in
                    self.pointerPositionSource.currentPosition().map { $0.isInside(frame) }
                },
                redactingText: loop.entrySecret,
                press: loop.verb == .click ? (loop.effectBefore, entry, { row in
                    guard let node = read?.snapshot.nodes.first(where: { $0.path == row.path }), let element = node.element,
                          let fresh = self.accessibilitySource(context: context).attributes(of: element, context: context) else { return false }
                    return fresh.value == node.attributes.value && fresh.title == node.attributes.title
                }) : nil,
                destinationJSON: entry.labelJSON ?? .null,
                windowTitleJSON: read?.rootTitle.map { MacScreenViewTextRedaction.redactedLegendString($0, valueChars: limits.valueChars) })
        }

        let signals = MacWaitSignals(collector: loop.collector, startedAt: performedAt)
        _ = await macSettle("act", signals: signals, patience: Double(effectWaitMs) / 1000,
            until: navigationVerb && loop.answer == nil ? MacActClosedLoop.navigationNotificationKinds.union(loop.background ? ["AXMenuOpened"] : []) : []) {
            if loop.after == nil, loop.background, loop.collector.kinds().contains("AXMenuOpened"), loop.menuLeftOpen == nil {
                loop.menuLeftOpen = self.accessibilityActSource(context: context).perform(
                    performed.target, action: "AXCancel", turn: turn, context: context) != .performed
            }
            (loop.read, loop.seam, loop.postAnchor) = await self.lookSnapshot(
                limits: limits, scope: MacLookScope.parse(loop.body["scope"]?.stringValue) ?? .page,
                pid: loop.framePid, anchored: true, anchorWindow: loop.frame.windowIdentity, completeWindow: loop.frame.completeWindow, context: context)
            loop.postEffect = nil
            let surface = loop.surface.flatMap { MacWindowSurface($0.window, context: context) }
            if let read = loop.read, loop.seam["window_minimized"] != .bool(true),
               let native = loop.actWindow.identity.nativeWindow, read.windowIdentity?.nativeWindow == native {
                let percept = MacPerceptionCompiler.compile(snapshot: read.snapshot,
                    secretContext: MacScreenViewTextRedaction.nodeSecretContext(read.snapshot.nodes),
                    app: read.app, windowTitle: read.rootTitle, focusPath: read.focusPath,
                    maxAffordances: loop.effectAffordanceCap, uncapped: loop.frame.completeWindow)
                let caps = MacPerceptionCompiler.comparisonCaps(for: percept,
                    maxAffordances: loop.frame.completeWindow ? nil : loop.effectAffordanceCap,
                    maxNodes: loop.frame.completeWindow ? nil : limits.maxNodes, maxDepth: loop.frame.completeWindow ? nil : limits.maxDepth)
                let diff = MacActClosedLoop.diff(before: loop.effectBefore, after: percept, afterWindowTitle: read.rootTitle, afterCaps: caps,
                    beforeCoversModals: loop.identityScoped.coversModals(in: self.accessibilitySource(context: context)),
                    afterCoversModals: read.coversModals(in: self.accessibilitySource(context: context)),
                    beforeSheetless: loop.surface?.sheets?.isEmpty, afterSheetless: surface?.sheets?.isEmpty,
                    pressedPath: loop.surface == nil ? nil : actedPath)
                loop.postEffect = (percept, diff, caps)
            }
            loop.settledTarget = self.accessibilityActSource(context: context).reread(performed.target, context: context)
            if let after = loop.after {
                let deed = self.observedDeedText(loop, context: context)
                let intrinsic = MacActClosedLoop.verify(declaration, value: deed?.shown == true ? deed?.value : nil,
                    valueBefore: performed.textBeforeWrite ?? textBeforeInput, redactingText: true)
                let focused = loop.body["after"]?.objectValue?["target"] == nil && context.textRestore == nil
                let reading = focused ? self.focusedActText(loop, acted: deed, context: context) : deed
                let location = focused ? "keyboard focus" : "handle \(loop.handle)"
                let condition = MacActClosedLoop.verify(.textDigest(after, location: location), value: reading?.value,
                    redactingText: reading?.shown == false)
                loop.settledText = reading.flatMap { $0.shown || condition.status == "acted" ? $0.value : nil }
                loop.afterVerdict = condition
                loop.settledVerdict = intrinsic.status == "acted_mismatch" ? intrinsic : condition
                return loop.settledVerdict.status == "acted"
                    || (condition.status == "acted_mismatch" && intrinsic.status == "acted")
            }
            let selected = loop.read?.snapshot.nodes.first { $0.path == loop.live.path }?.attributes.selected
            loop.settledVerdict = self.settleActAnswer(loop, intrinsic: verdict(loop.postEffect?.diff, selected: selected, read: loop.read, seen: surface),
                held: performed.method == "already_held", context: context)
            return loop.settledVerdict.status == "acted" || loop.menuLeftOpen != nil
        }
        return (signals, effectWaitMs, limits)
    }

    static func deedTextIsReadable(_ value: String, at node: MacAXNode, in nodes: [MacAXNode]) -> Bool {
        node.attributes.role == "AXTextField" && textIsReadable(value, at: node, in: nodes)
    }

    static func textIsReadable(_ value: String, at node: MacAXNode, in nodes: [MacAXNode], valueChars: Int = MacAXLimits.hardValueChars) -> Bool {
        !node.attributes.labelUnreadable && valueIsVisible(value, at: node, in: nodes, valueChars: valueChars)
    }

    static func descriptionOnlyGap(_ attributes: MacAXAttributes) -> Bool {
        !attributes.attributeGaps.isEmpty && attributes.attributeGaps.allSatisfy { $0.hasPrefix("AXDescription:") }
    }

    static func declaredText(_ value: String, at node: MacAXNode, in nodes: [MacAXNode], native: MacAXNativeElementIdentity?,
                             valueChars: Int = .max, context: MacOperationContext) -> (value: String, shown: Bool)? {
        if valueIsVisible(value, at: node, in: nodes, valueChars: valueChars) { return (value, true) }
        let attributes = node.attributes
        let captions = MacScreenViewTextRedaction.nodeSecretContext(nodes)
        guard let native, context.textRestore == nil, descriptionOnlyGap(attributes),
              valueIsVisible(value, at: node, in: nodes, valueChars: valueChars, despiteDescription: true),
              !MacScreenViewTextRedaction.enclosingKinds(forNodeAt: attributes.frame, path: node.path, among: captions.enclosingCaptions).any,
              !captions.secretLabelFrames.contains(where: { label in
                  attributes.frame.map { label != $0 && MacScreenViewTextRedaction.labelDistance(label, forValueAt: $0,
                      proximity: MacScreenViewTextRedaction.proximityPoints) != nil } ?? true
              }),
              MacAXExecutionLane.sync({ MacAXAttributeRead.labelNamesNoSecret(native.element, role: attributes.role,
                  frame: attributes.frame, context: context) }) else { return nil }
        return (value, false)
    }

    private static func valueIsVisible(_ value: String, at node: MacAXNode, in nodes: [MacAXNode], valueChars: Int,
                                       despiteDescription: Bool = false) -> Bool {
        let attributes = node.attributes
        guard !attributes.attributeGaps.contains(where: { $0.hasPrefix("AXValue:") }),
              !MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole, label: attributes.title, value: value) else { return false }
        let gaps = despiteDescription ? attributes.attributeGaps.filter { !$0.hasPrefix("AXDescription:") } : attributes.attributeGaps
        let candidate = MacAXNode(attributes: MacAXAttributes(role: attributes.role, subrole: attributes.subrole,
            title: attributes.title, value: value, frame: attributes.frame, attributeGaps: gaps), path: node.path)
        let captions = MacScreenViewTextRedaction.nodeSecretContext(nodes)
        let redacted = MacScreenViewTextRedaction.redactedNodeFields(candidate, valueChars: valueChars, context: captions)
        guard case .string(let visible)? = redacted["value"] else { return value.isEmpty && redacted["value"] == nil }
        return visible.utf8.elementsEqual(value.utf8)
    }

    static func readableEditor(_ native: MacAXNativeElementIdentity, role: String, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            guard MacActClosedLoop.canType(role: role),
                  (try? MacAXAttributeRead.checkedText(native.element, kAXRoleAttribute, context: context)) == role,
                  let subrole = try? MacAXAttributeRead.checkedText(native.element, kAXSubroleAttribute, context: context) else { return false }
            return !MacActClosedLoop.isSecureField(role: role, subrole: subrole)
        }
    }

    static func editorText(_ node: MacAXNode, in nodes: [MacAXNode], native: MacAXNativeElementIdentity,
                           field: MacLookAffordance?, confirming insertion: String? = nil,
                           context: MacOperationContext) -> (value: String, shown: Bool)? {
        let attributes = node.attributes
        guard MacActClosedLoop.canType(role: attributes.role),
              field?.secret != true, !MacLookFrame.withheld(field?.valueJSON), !MacLookFrame.withheld(field?.labelJSON),
              !attributes.attributeGaps.contains(where: { $0.hasPrefix("AXSubrole:") || $0.hasPrefix("AXValue:") }),
              !MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole, label: attributes.title) else { return nil }
        let value = attributes.value ?? MacAXExecutionLane.sync { () -> String? in
            guard readableEditor(native, role: attributes.role, context: context) else { return nil }
            return MacAXAttributeRead.copyRaw(native.element, kAXValueAttribute, context: context) as? String
        }
        guard let value else { return nil }
        if let insertion, !value.utf8.elementsEqual(insertion.utf8) { return nil }
        if attributes.labelUnreadable {
            guard let field, field.labelSource == "unreadable" else { return nil }
            let shown: String
            switch field.valueJSON {
            case .string(let text)?: shown = text
            case nil where value.isEmpty: shown = ""
            default: return nil
            }
            guard shown.utf8.elementsEqual(value.utf8),
                  !attributes.attributeGaps.contains(where: { $0.hasPrefix("AXTitle:") || $0.hasPrefix("caption read:") }),
                  !MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole, label: attributes.title, value: shown) else { return nil }
            if insertion != nil { return (shown, true) }
        }
        return declaredText(value, at: node, in: nodes, native: native, context: context)
    }

    private func focusedActText(_ loop: MacClosedLoopAct, acted: (value: String, shown: Bool)?,
                                context: MacOperationContext) -> (value: String, shown: Bool)? {
        guard accessibilitySource(context: context).frontmostApp()?.processIdentifier == loop.framePid,
              let read = loop.read, let focus = loop.postEffect?.percept.focus,
              let node = read.snapshot.nodes.first(where: { $0.path == focus.path }),
              MacActClosedLoop.canType(role: focus.role), !MacLookFrame.withheld(focus.labelJSON),
              let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
              let element = node.element.flatMap(source.element),
              let current = MacAXWindowIdentity.Focus.read(pid: loop.framePid, context: context),
              let native = current.element, current.window == loop.actWindow.identity.nativeWindow,
              native == MacAXNativeElementIdentity(element: element) else { return nil }
        if focus.path == loop.live.path { return acted }
        let field = loop.postEffect?.percept.affordances.first { $0.path == focus.path }
        return Self.editorText(node, in: read.snapshot.nodes, native: native, field: field, context: context)
    }

    private func observedDeedText(_ loop: MacClosedLoopAct, context: MacOperationContext) -> (value: String, shown: Bool)? {
        guard let nodes = loop.read?.snapshot.nodes, let percept = loop.postEffect?.percept,
              let entry = MacLookFrame.entries(from: percept).values.first(where: { $0.path == loop.live.path }),
              !entry.secret, !entry.ambiguous, let node = nodes.first(where: { $0.path == entry.path }),
              let target = loop.settledTarget, target.role == "AXTextField", let value = target.value,
              value.utf8.elementsEqual((node.attributes.value ?? "").utf8),
              node.attributes.role == "AXTextField", !node.attributes.labelUnreadable || Self.descriptionOnlyGap(node.attributes) else { return nil }
        let native = (accessibilitySource(context: context) as? SystemMacAXElementSource).flatMap { source in
            node.element.flatMap(source.element).map(MacAXNativeElementIdentity.init(element:))
        }
        return Self.declaredText(value, at: node, in: nodes, native: native, valueChars: MacAXLimits.hardValueChars, context: context)
    }

    func cleanupActText(_ loop: MacClosedLoopAct, performed: MacActPerformed, stop: URL?, turn: Turn,
                        context: MacOperationContext) async -> [String: JSONValue] {
        func skipped(_ reason: String, note: String? = nil) -> [String: JSONValue] {
            var receipt: [String: JSONValue] = ["ran": .bool(false), "verified": .bool(false),
                "status": .string("skipped"), "skipped_reason": .string(reason)]
            receipt["note"] = note.map(JSONValue.string)
            return receipt
        }
        let attempted = performed.extra["ax_emission_attempted"] == .bool(true)
        func stopped() -> [String: JSONValue] {
            skipped("stopped", note: attempted
                ? "The deed attempted a write. The field was left as it stood at Stop. Read it to confirm what landed."
                : "The deed attempted no value write before Stop.")
        }
        if Task.isCancelled || ChatCancelFlag.isRaised(stop) { return stopped() }
        guard performed.method == "ax_set_value", attempted,
              let previous = performed.textBeforeWrite,
              let written = performed.expectedText, !previous.utf8.elementsEqual(written.utf8) else { return skipped("no_reversible_write") }
        guard loop.afterVerdict?.status != "acted" else { return skipped("after_satisfied") }
        guard loop.afterVerdict?.status == "acted_mismatch" else { return skipped("after_unobserved") }
        guard loop.body["after"]?.objectValue?["target"] != nil || loop.postEffect?.percept.focus?.path == loop.live.path,
              loop.settledText?.utf8.elementsEqual(written.utf8) == true,
              let read = loop.read, let postEffect = loop.postEffect else {
            return skipped("write_not_held")
        }
        guard let driver = context.driver, driver.allowsAction(context: context) else { return skipped("act_authority_ended") }
        let frame = MacLookFrame.from(percept: postEffect.percept, frameId: UUID().uuidString, capturedAt: now(),
            windowTitle: read.rootTitle, windowIdentity: loop.actWindow.identity,
            caps: postEffect.caps, completeWindow: loop.frame.completeWindow)
        guard let entry = frame.entries.values.first(where: { $0.path == loop.live.path }),
              let app = frame.bundleId ?? frame.appName else { return skipped("restore_target_unobserved") }
        let body: [String: JSONValue] = [
            "verb": .string("type"), "mode": .string("replace"), "text": .string(previous),
            "handle": .string(entry.handle), "frame_id": .string(frame.frameId),
            "app": .string(app),
            "background": .bool(loop.background),
            "after": .object(["expect": .string("text"), "value": .string(SHA256Hex.of(utf8: previous))]),
        ]
        let restore = MacTextRestore(targetHandle: performed.target.handle, written: written)
        let inverseContext = context.with(\.batchFrames, [frame.frameId: frame]).with(\.capture, nil)
            .with(\.textRestore, restore).with(\.textDeedStop, stop)
        let traceBus = TurnTraceContext.bus
        let result: MacControlResult? = await withTaskCancellationHandler {
            await settle {
                guard !ChatCancelFlag.isRaised(stop), driver.allowsAction(context: inverseContext) else {
                    return nil
                }
                do {
                    return try await TurnTraceContext.$bus.withValue(traceBus) {
                        try await TurnTraceContext.$turnId.withValue(turn.id) {
                            try await self.dispatchActTextRestore(body, turn: turn, context: inverseContext)
                        }
                    }
                }
                catch { return MacControlResult(ok: false, action: "act", output: .object(["status": .string("outcome_unknown")]),
                    error: "restore_dispatch_unconfirmed", durationMs: 0) }
            }
        } onCancel: {
            driver.cancel()
        }
        guard let result else {
            if Task.isCancelled || ChatCancelFlag.isRaised(stop) { return stopped() }
            return skipped("act_authority_ended")
        }
        let reply = result.output.objectValue ?? [:]
        let bodyResult = reply["body_result"]?.objectValue?["output"]?.objectValue
        let output = bodyResult ?? reply
        let settlementFailed = reply["status"] == .string("settlement_failed")
        let unknown = reply["status"] == .string("outcome_unknown") || (settlementFailed && bodyResult == nil)
        let ran = output["ax_emission_attempted"] == .bool(true)
        var receipt: [String: JSONValue]
        if !ran, !unknown, Task.isCancelled || ChatCancelFlag.isRaised(stop) {
            receipt = stopped()
        } else {
            let status: JSONValue = unknown ? .string("outcome_unknown") : settlementFailed ? .string("settlement_failed")
                : ran ? output["status"] ?? .string("acted_unobserved") : .string("refused")
            receipt = ["ran": unknown ? .null : .bool(ran), "verified": .bool(ran && output["verified"] == .bool(true)), "status": status]
            receipt["note"] = settlementFailed ? result.error.map(JSONValue.string)
                : (output["status_note"]?.stringValue ?? output["ax_cause"]?.stringValue ?? result.error).map(JSONValue.string)
        }
        receipt["operation_id"] = result.operationId.map(JSONValue.string)
        return receipt
    }

    private func dispatchActTextRestore(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult {
        let response = try await dispatch(action: "act", body: body, turn: turn, context: context)
        guard response.output.objectValue?["status"] == .string("outcome_unknown"),
              let execution = MacControlInFlightRegistry.shared.execution(key: response.pendingExecutionKey) else { return response }
        do { try await execution.waitForSettlement() }
        catch { if let settled = execution.settledResult { return settled }; throw error }
        return execution.settledResult ?? response
    }

    func composeActReceipt(_ loop: MacClosedLoopAct, performed: MacActPerformed, performedAt: Date, effectWaitMs: Int, context: MacOperationContext) {
        loop.observation?.stop()
        let wait = MacActClosedLoop.effectWait(collector: loop.collector, startedAt: performedAt)
        if performed.ok, performed.method != "already_held", context.textRestore == nil, let sent = context.sentInput {
            let target = "handle \(performed.actedHandle)"
            if performed.extra["key_window_changed_after_actuation"] == .bool(true) {
                sent.record("interrupted", at: target)
            } else {
                sent.record(loop.verb.rawValue, at: target, text: loop.text, label: loop.entry.label,
                    secret: loop.entrySecret || MacLookFrame.withheld(loop.entry.valueJSON) || MacLookFrame.withheld(loop.entry.labelJSON))
            }
        }
        let redactValue = loop.verb == .type
        loop.effect = [
            "observed": .bool(wait.observed),
            "observer_installed": .bool(loop.observerInstalled),
            "wait_ms": .int(Int64(effectWaitMs)),
            "notifications": .array(wait.notifications.map { .string($0) }),
            "notification_count": .int(Int64(wait.notificationCount)),
            "acted_element": .object([
                "handle": .string(performed.actedHandle),
                "before": MacActReceiptRendering.actedElementJSON(
                    performed.target,
                    redactingValue: redactValue || loop.entrySecret,
                    labelJSON: loop.entry.labelJSON,
                    valueJSON: loop.entry.valueJSON
                ),
                "after": loop.settledTarget.map {
                    MacActReceiptRendering.actedElementJSON(
                        $0,
                        redactingValue: redactValue || loop.entrySecret,
                        labelJSON: loop.entrySecret ? loop.entry.labelJSON : nil
                    )
                } ?? .null,
            ]),
        ]
        if let firstMs = wait.firstNotificationMs {
            loop.effect["first_notification_ms"] = .int(Int64(firstMs))
        }
        if !wait.observed {
            loop.effect["reason"] = .string("none_observed")
        }

        loop.output = [
            "ok": .bool(performed.ok),
            "status": .string(performed.ok ? "acted_unobserved" : "failed"),
            "verb": .string(loop.verb.rawValue),
            "handle": .string(loop.handle),
            "performed": .bool(performed.ok),
            "method": .string(performed.method),
            "requested_action": .string(performed.requestedAction),
            "path": .array(loop.live.path.map { .int(Int64($0)) }),
            "seam": .object(loop.seam),
            "verified": .bool(false),
            "value_redacted": .bool(redactValue),
        ]
        if loop.entry.ambiguous {
            loop.output["handle_ambiguous"] = .bool(true)
            loop.output["handle_ambiguity"] = .string(
                "that handle was a position-derived ordinal among identical elements — it names "
                + "whatever now sits at that position; re-look if the container may have reordered"
            )
        }
        for (key, value) in performed.extra { loop.output[key] = value }
        if let error = performed.error { loop.output["error"] = .string(error) }
        let frontAfter = accessibilitySource(context: context).frontmostApp()
        loop.output["front_app_changed"] = .bool(loop.frontBefore?.processIdentifier != frontAfter?.processIdentifier)
        loop.output["background"] = .bool(loop.background)
        if let menuLeftOpen = loop.menuLeftOpen {
            loop.output["menu_opened"] = .bool(true)
            loop.output["menu_left_open"] = .bool(menuLeftOpen)
        }
        if let answer = loop.answer { loop.output["answer"] = answer.receipt }
        if loop.after != nil, context.textRestore == nil {
            loop.output["answer"] = .object(["value": loop.settledText.flatMap { MacActClosedLoop.receiptText($0) }.map(JSONValue.string) ?? .null])
        }
    }

    func reportActWithoutFrame(_ loop: MacClosedLoopAct, performed: MacActPerformed, framePredatesCleanup: Bool,
                               restoringText: Bool) async -> MacControlResult {
        if framePredatesCleanup {
            await lookFrameStore.discard(frameId: loop.frame.frameId)
        } else if !restoringText {
            await lookFrameStore.invalidate()
        }
        let (percept, note): (String, String) = {
            if framePredatesCleanup {
                return ("frame_predates_cleanup", "The deed's post-write frame predates cleanup. Read this window again before acting.")
            }
            if loop.seam["window_minimized"] == .bool(true) {
                let name = loop.read?.app?.name ?? "The app"
                return (
                    "window_minimized",
                    "\(name)'s window is minimized. go name:\"\(name)\" brings it back. "
                    + "Its menu bar still works: mac.act app:\"\(name)\" target:\"File > New\" makes a new window."
                )
            }
            switch loop.postAnchor {
            case .appGone?:
                return (
                    "frame_app_gone",
                    "the action ran, but the app you looked at no longer publishes a window — the old "
                    + "frame is discarded; call mac.look when it is back"
                )
            case .windowGone?:
                return (
                    "frame_window_gone",
                    "the action ran, and the window you looked at is gone (it closed, or the action closed "
                    + "it) — the old frame is discarded; call mac.look at whatever is up now"
                )
            case .windowDrifted(let reason)?:
                return (
                    "window_drifted:\(reason)",
                    "the action ran, but that app now has more than one window that could be the one "
                    + "you looked at, so nothing was re-read — the old frame is discarded; call "
                    + "mac.look to re-anchor"
                )
            case .rendererUnavailable(let reason)?:
                return ("renderer_accessibility_unavailable", "The action ran, but renderer accessibility could not be read back: " + reason)
            case .selfProcess?:
                return (
                    Self.selfInspectionError,
                    "the action ran, but the target now resolves to NativeAgent's own process, which "
                    + "AX must not re-read — the old frame is discarded; call mac.look at another "
                    + "app's window"
                )
            case .read?, nil:
                return (
                    "no_frontmost_window",
                    "the action ran, but there is no window to look at afterwards — the old frame is "
                    + "discarded; call mac.look when a window is up again"
                )
            }
        }()
        loop.effect["percept"] = .string(percept)
        if performed.ok || (loop.after != nil && performed.method == "ax_set_value") {
            let classification = loop.settledVerdict
            loop.output.merge(classification.receipt) { _, new in new }
            loop.effect["observed"] = .bool(classification.status != "acted_unobserved")
            loop.effect["reason"] = classification.reason.map(JSONValue.string)
        }
        loop.output["effect"] = .object(loop.effect)
        loop.output["frame_id"] = .null
        loop.output["frame_invalidated"] = .bool(true)
        loop.output["glance"] = .null
        loop.output["how_to_read"] = .string(note)
        return actResult(loop, performed: performed)
    }

    func reportActFreshFrame(_ loop: MacClosedLoopAct, performed: MacActPerformed, read: MacAXRead,
                             postEffect: (percept: MacLookPercept, diff: MacActClosedLoop.EffectDiff, caps: MacLookCompileCaps),
                             limits: MacAXLimits, context: MacOperationContext) async -> MacControlResult {
        let after = postEffect.percept
        let diff = postEffect.diff
        for (key, value) in MacActReceiptRendering.effectDiffJSON(diff, valueChars: limits.valueChars) {
            loop.effect[key] = value
        }
        let classification = loop.settledVerdict
        let judged = performed.ok || (loop.after != nil && performed.method == "ax_set_value")
        if judged { loop.output.merge(classification.receipt) { _, new in new } }
        loop.effect["observed"] = .bool(judged && classification.status != "acted_unobserved")
        if let reason = classification.reason { loop.effect["reason"] = .string(reason) }
        else { loop.effect.removeValue(forKey: "reason") }
        if diff.addedTotal > MacActClosedLoop.maxDiffRows {
            loop.effect["summary"] = MacActReceiptRendering.denseEffectSummaryJSON(
                diff: diff,
                after: after,
                snapshot: read.snapshot
            )
        }
        loop.output["effect"] = .object(loop.effect)
        if context.textRestore != nil { return actResult(loop, performed: performed) }

        if loop.frame.completeWindow, !read.snapshot.truncationReasons.contains("time_budget") {
            context.capture?.walked = (read, loop.seam)
            context.capture?.percept = after
        }

        let capturedAt = now()
        let newFrameId = UUID().uuidString
        await lookFrameStore.record(MacLookFrame.from(
            percept: after,
            frameId: newFrameId,
            capturedAt: capturedAt,
            windowTitle: read.rootTitle,
            windowIdentity: read.windowIdentity ?? loop.frame.windowIdentity,
            caps: postEffect.caps,
            completeWindow: loop.frame.completeWindow
        ), context: context)
        loop.output["frame_id"] = .string(newFrameId)
        loop.output["captured_at"] = .string(NativeTimestampFormat.plainZulu(capturedAt))
        loop.output["frame_ttl_seconds"] = .int(Int64(MacLookFrameStore.ttlSeconds))
        loop.output["glance"] = .string(after.glanceLine(leading: MacActReceiptRendering.actedReadout(diff: diff, after: after)))
        loop.output["how_to_read"] = .string(
            "`effect` is what changed: the notifications the app fired, the acted element before/after, "
            + "`readouts_changed` (the read-only values — a total, a display, a status line — that moved, "
            + "which is where the ANSWER to what you just did usually is), and changed affordances by handle. "
            + "Affordance additions and removals count as changes when `diff_comparable` is true. "
            + "`frame_id` is a FRESH frame compiled after "
            + "the action — keep acting on handles from it. Handles from the previous frame are dead. "
            + (judged && classification.status == "acted"
                ? "You do NOT need to call mac.look to find out whether this landed."
                : "This result does not establish that it landed (`status_note` says why); read where its answer shows before acting again.")
        )

        return actResult(loop, performed: performed)
    }

    private func actResult(_ loop: MacClosedLoopAct, performed: MacActPerformed) -> MacControlResult {
        let judgedDeed = loop.after != nil && (performed.method == "ax_set_value" || performed.method == "already_held")
        let verdict = loop.settledVerdict
        let unread = judgedDeed && !loop.restoreText && performed.ok && verdict.status == "acted_unobserved"
            && verdict.reason.map(MacFourVerbs.unreadChecks.contains) == true
        let ok = judgedDeed ? verdict.status == "acted" || unread : performed.ok
        let error = judgedDeed ? (ok ? nil : verdict.reason ?? performed.error ?? verdict.status) : performed.error
        loop.output["ok"] = .bool(ok)
        loop.output["error"] = error.map(JSONValue.string)
        if judgedDeed || loop.answer != nil {
            loop.output["expectation"] = unread ? .string("unread") : verdict.status == "acted" ? .string("met")
                : verdict.status == "acted_mismatch" ? .string("unmet") : nil
        }
        return MacControlResult(
            ok: ok,
            action: "act",
            output: .object(loop.output),
            error: error,
            durationMs: Int(now().timeIntervalSince(loop.started) * 1000)
        )
    }
}
