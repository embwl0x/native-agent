import AppKit
import ApplicationServices
import CoreGraphics
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import UserNotifications
// Blueprint: | `MacControl+ClosedLoopAction.swift` | Run a Mac action through same-window admission and effect verification |

extension MacControl {
    struct MacActPerformed {
        var ok: Bool
        var method: String
        var requestedAction: String

        var error: String?
        var target: MacAXActTarget
        var postState: MacAXActTarget?
        var actedHandle: String
        var extra: [String: JSONValue] = [:]
        var expectedText: String? = nil
        var textBeforeWrite: String? = nil
    }

    struct MacActRequest {
        let verb: MacActVerb
        let handle: String
        let frameId: String
        let text: String?
        let typeMode: MacTypeMode
        let direction: MacActScrollDirection
        let scrollAmount: Int
        let waitMs: Int
        let background: Bool
        let after: String?
        let restoreText: Bool
        let answerHandle: String?
    }

    enum MacActGate<Admitted> {
        case refused(MacControlResult)
        case admitted(Admitted)
    }

    final class MacClosedLoopAct {
        let body: [String: JSONValue]
        let started: Date
        let verb: MacActVerb
        let handle: String
        let text: String?
        let typeMode: MacTypeMode
        let direction: MacActScrollDirection
        let scrollAmount: Int
        let waitMs: Int
        let background: Bool
        let after: String?
        let restoreText: Bool
        let frontBefore: MacAXAppInfo?
        let entry: MacLookFrameEntry
        let frame: MacLookFrame
        let framePid: Int32
        let actWindows: [MacAXWindowRef]
        let actWindow: MacAXWindowRef
        let identityScoped: MacAXRead
        let live: MacLookAffordance
        let target: MacAXActTarget
        let placement: MacSavePanelPlacement?
        let entrySecret: Bool
        let effectAffordanceCap: Int
        let effectBefore: MacLookFrame
        var surface: MacWindowSurface?
        var listed: [MacAXNativeElementIdentity]?
        let collector = MacAXEffectCollector()
        var observation: (any MacAXEffectObservation)?
        var observerInstalled = false
        var read: MacAXRead?
        var postEffect: (percept: MacLookPercept, diff: MacActClosedLoop.EffectDiff, caps: MacLookCompileCaps)?
        var seam: [String: JSONValue] = [:]
        var postAnchor: MacAnchoredRead?
        var menuLeftOpen: Bool?
        var settledTarget: MacAXActTarget?
        var settledVerdict = MacActClosedLoop.ActClassification(status: "acted_unobserved", reason: "effect_unreadable")
        var afterVerdict: MacActClosedLoop.ActClassification?
        var settledText: String?
        var answer: MacActAnswer?
        var effect: [String: JSONValue] = [:]
        var output: [String: JSONValue] = [:]

        init(body: [String: JSONValue], started: Date, request: MacActRequest, frontBefore: MacAXAppInfo?, entry: MacLookFrameEntry,
             frame: MacLookFrame, framePid: Int32, actWindows: [MacAXWindowRef], actWindow: MacAXWindowRef, identityScoped: MacAXRead,
             live: MacLookAffordance, target: MacAXActTarget, placement: MacSavePanelPlacement?, entrySecret: Bool, effectAffordanceCap: Int,
             effectBefore: MacLookFrame) {
            self.body = body
            self.started = started
            self.verb = request.verb
            self.handle = request.handle
            self.text = request.text
            self.typeMode = request.typeMode
            self.direction = request.direction
            self.scrollAmount = request.scrollAmount
            self.waitMs = request.waitMs
            self.background = request.background
            self.after = request.after
            self.restoreText = request.restoreText
            self.frontBefore = frontBefore
            self.entry = entry
            self.frame = frame
            self.framePid = framePid
            self.actWindows = actWindows
            self.actWindow = actWindow
            self.identityScoped = identityScoped
            self.live = live
            self.target = target
            self.placement = placement
            self.entrySecret = entrySecret
            self.effectAffordanceCap = effectAffordanceCap
            self.effectBefore = effectBefore
        }
    }

    func handleAct(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let started = now()

        let request: MacActRequest
        switch parseActRequest(body, restoringText: context.textRestore != nil) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): request = admitted
        }
        let stop = request.after == nil ? nil : context.textDeedStop ?? ChatCancelFlag.stop(on: turn)
        let frontBefore = accessibilitySource(context: context).frontmostApp()

        let anchor: (entry: MacLookFrameEntry, frame: MacLookFrame, framePid: Int32)
        switch await anchorActFrame(body, handle: request.handle, frameId: request.frameId, started: started, turn: turn, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): anchor = admitted
        }
        let windows: (actWindows: [MacAXWindowRef], actWindow: MacAXWindowRef)
        switch await matchActWindow(handle: request.handle, frame: anchor.frame, framePid: anchor.framePid, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): windows = admitted
        }
        let identity: (identityLimits: MacAXLimits, identityRead: MacAXRead, identityScoped: MacAXRead, identityPercept: MacLookPercept)
        switch await readActIdentity(body, handle: request.handle, frame: anchor.frame, framePid: anchor.framePid, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): identity = admitted
        }
        let resolved: (live: MacLookAffordance, target: MacAXActTarget)
        switch await resolveActTarget(entry: anchor.entry, handle: request.handle, frame: anchor.frame, framePid: anchor.framePid,
                                actWindow: windows.actWindow, identityScoped: identity.identityScoped, identityPercept: identity.identityPercept,
                                verb: request.verb, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): resolved = admitted
        }
        let fresh: (placement: MacSavePanelPlacement?, entrySecret: Bool, entry: MacLookFrameEntry)
        switch refreshActEntry(anchor.entry, verb: request.verb, text: request.text, handle: request.handle, target: resolved.target,
                               identityPercept: identity.identityPercept) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): fresh = admitted
        }
        if let restore = context.textRestore, resolved.target.handle != restore.targetHandle {
            return injectionRefusal(action: "act", error: "restore_target_changed", status: 409, extra: ["effects": .string("none")])
        }
        if request.after != nil {
            guard fresh.placement == nil, !fresh.entrySecret, !fresh.entry.ambiguous,
                  resolved.target.role == "AXTextField", turn.macContinuation?.isPending != true else {
                return injectionRefusal(action: "act", error: "reversible_text_target_required", status: 409,
                    extra: ["effects": .string("none"), "guidance": .string("Use an unambiguous, non-secret AXTextField. Path placement and continuations are unavailable for deeds.")])
            }
            let nodes = identity.identityScoped.snapshot.nodes
            guard let node = nodes.first(where: { $0.path == resolved.live.path }),
                  let prior = resolved.target.value, prior.utf8.elementsEqual((node.attributes.value ?? "").utf8),
                  Self.deedTextIsReadable(prior, at: node, in: nodes) else {
                return injectionRefusal(action: "act", error: "reversible_text_baseline_unavailable", status: 409,
                    extra: ["effects": .string("none")])
            }
            guard let text = request.text, Self.deedTextIsReadable(text, at: node, in: nodes) else {
                return injectionRefusal(action: "act", error: "reversible_text_replacement_unreadable", status: 409,
                    extra: ["effects": .string("none")])
            }
            if request.restoreText, MacSavePanelPlacement.isNameField(role: resolved.target.role, label: resolved.target.title),
               MacSavePanelPlacement.split(prior) != nil {
                return injectionRefusal(action: "act", error: "reversible_text_baseline_is_path", status: 409,
                    extra: ["effects": .string("none")])
            }
        }

        let answer: MacActAnswer?
        switch resolveActAnswer(request, frame: anchor.frame, identityScoped: identity.identityScoped,
                                identityPercept: identity.identityPercept, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): answer = admitted
        }

        let baseline = actEffectBaseline(body, started: started, frame: anchor.frame, framePid: anchor.framePid, actWindow: windows.actWindow,
            identityLimits: identity.identityLimits, identityRead: identity.identityRead, identityScoped: identity.identityScoped,
            identityPercept: identity.identityPercept)
        let loop = MacClosedLoopAct(body: body, started: started, request: request, frontBefore: frontBefore, entry: fresh.entry,
            frame: anchor.frame, framePid: anchor.framePid, actWindows: windows.actWindows, actWindow: windows.actWindow,
            identityScoped: identity.identityScoped, live: resolved.live, target: resolved.target, placement: fresh.placement,
            entrySecret: fresh.entrySecret, effectAffordanceCap: baseline.effectAffordanceCap, effectBefore: baseline.effectBefore)
        loop.answer = answer
        defer { loop.observation?.stop() }
        if let refusal = installActObserver(loop) { return refusal }
        if [.click, .doubleClick, .rightClick, .open, .dismiss].contains(loop.verb) {
            loop.surface = MacWindowSurface(loop.actWindow.identity, context: context)
            if loop.verb != .dismiss { loop.listed = MacWindowSurface.listed(loop.framePid, context) }
        }

        let textBeforeInput = loop.verb == .type ? accessibilityActSource(context: context).reread(loop.target, context: context)?.value : nil
        let performedAt = now()
        let expect: MacBodyNerve.ExpectationKind = loop.verb == .dismiss ? .dismiss : loop.placement != nil ? .sheet : .elementOrSurface
        let held = await MacBodyNerve.holding(loop.actWindow.identity, turn: turn, context: context, background: loop.background,
                                              expect: expect) { () -> (MacActPerformed, Int, MacAXLimits)? in
            guard let performed = await actuateAct(loop, turn: turn, context: context.with(\.textDeedStop, stop)) else { return nil }
            let (signals, effectWaitMs, limits) = await settleActEffect(loop, performed: performed, textBeforeInput: textBeforeInput,
                performedAt: performedAt, turn: turn, context: context)
            signals.stop()
            return (performed, effectWaitMs, limits)
        }
        guard let (performed, effectWaitMs, limits) = held.value else { return actMechanismRefusal(loop) }
        composeActReceipt(loop, performed: performed, performedAt: performedAt, effectWaitMs: effectWaitMs, context: context)
        var framePredatesCleanup = false
        if loop.restoreText {
            let receipt = await cleanupActText(loop, performed: performed, stop: stop, turn: turn, context: context)
            loop.output["cleanup_receipt"] = .object(receipt)
            framePredatesCleanup = receipt["ran"] == .bool(true) || receipt["status"] == .string("outcome_unknown")
        }
        loop.output.merge(held.receipt) { _, new in new }
        let modal = loop.postEffect?.percept.modal
        let isSheet = modal?.role == kAXSheetRole || modal?.subrole == kAXSheetRole
        if held.receipt["sheet_appeared"] == .bool(true) || (loop.postEffect?.diff.modalAppeared == true && isSheet) {
            loop.output["sheet_appeared"] = .bool(true)
            loop.output["modal_appeared"] = .bool(true)
            if isSheet { loop.output["modal"] = modal?.toJSON(valueChars: limits.valueChars) }
        }

        guard !framePredatesCleanup, let read = loop.read, let postEffect = loop.postEffect,
              loop.seam["window_minimized"] != .bool(true) else {
            return await reportActWithoutFrame(loop, performed: performed, framePredatesCleanup: framePredatesCleanup,
                restoringText: context.textRestore != nil)
        }
        return await reportActFreshFrame(loop, performed: performed, read: read, postEffect: postEffect, limits: limits, context: context)
    }
}
