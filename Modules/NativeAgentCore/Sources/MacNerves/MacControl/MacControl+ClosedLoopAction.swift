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
        var actedHandle: String
        var extra: [String: JSONValue] = [:]
        var expectedText: String? = nil
        var textBeforeWrite: String? = nil

        var isUnsettled: Bool {
            extra["effects_may_have_occurred"] == .bool(true) || extra["ax_outcomes"]?.arrayValue?.last?.objectValue?["ax_outcome"] == .string(MacAXActOutcome.Status.unanswered.rawValue)
        }
        var erredAfterSending: Bool { !ok && MacControl.accessibilityErredAfterSending(extra) }
    }

    static func accessibilityErredAfterSending(_ receipt: [String: JSONValue]) -> Bool {
        guard let last = receipt["ax_outcomes"]?.arrayValue?.last?.objectValue else { return false }
        return last["ax_emission_attempted"] == .bool(true) && !MacAXActOutcome.wasSent(.object(last))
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
        let after: String?
        let restoreText: Bool
        let entry: MacLookFrameEntry
        let frame: MacLookFrame
        let framePid: Int32
        let actWindows: [MacAXWindowRef]
        let actWindow: MacAXWindowRef
        let identityScoped: MacAXRead
        let live: MacLookAffordance
        let target: MacAXActTarget
        let panel: MacFilePanel?
        let folder: URL?
        let entrySecret: Bool
        let effectAffordanceCap: Int
        let effectBefore: MacLookFrame
        var surface: MacWindowSurface?
        var listed: [MacAXNativeElementIdentity]?
        let collector = MacAXEffectCollector()
        var observation: (any MacAXEffectObservation)?
        var read: MacAXRead?
        var postEffect: (percept: MacLookPercept, diff: MacActClosedLoop.EffectDiff, caps: MacLookCompileCaps)?
        var seam: [String: JSONValue] = [:]
        var postAnchor: MacAnchoredRead?
        var settledTarget: MacAXActTarget?
        var settledVerdict = MacActClosedLoop.ActClassification(status: "acted_unobserved", reason: "effect_unreadable")
        var afterVerdict: MacActClosedLoop.ActClassification?
        var settledText: String?
        var answerRead = false
        var saving: MacSavedFile?
        var savedFile: MacSavedFile.Seen?
        var scroller: MacScroller?
        var answer: MacActAnswer?
        var effect: [String: JSONValue] = [:]
        var output: [String: JSONValue] = [:]

        init(body: [String: JSONValue], started: Date, request: MacActRequest, entry: MacLookFrameEntry,
             frame: MacLookFrame, framePid: Int32, actWindows: [MacAXWindowRef], actWindow: MacAXWindowRef, identityScoped: MacAXRead,
             live: MacLookAffordance, target: MacAXActTarget, panel: MacFilePanel?, folder: URL?, entrySecret: Bool, effectAffordanceCap: Int,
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
            self.after = request.after
            self.restoreText = request.restoreText
            self.entry = entry
            self.frame = frame
            self.framePid = framePid
            self.actWindows = actWindows
            self.actWindow = actWindow
            self.identityScoped = identityScoped
            self.live = live
            self.target = target
            self.panel = panel
            self.folder = folder
            self.entrySecret = entrySecret
            self.effectAffordanceCap = effectAffordanceCap
            self.effectBefore = effectBefore
        }
    }

    private func admitAct(_ body: [String: JSONValue], started: Date, turn: Turn,
                          context: MacOperationContext) async -> MacActGate<MacClosedLoopAct> {
        let request: MacActRequest
        switch parseActRequest(body, restoringText: context.textRestore != nil) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): request = admitted
        }
        let anchor: (entry: MacLookFrameEntry, frame: MacLookFrame, framePid: Int32)
        switch await anchorActFrame(body, handle: request.handle, frameId: request.frameId, started: started, turn: turn, context: context) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): anchor = admitted
        }
        let windows: (actWindows: [MacAXWindowRef], actWindow: MacAXWindowRef)
        switch await matchActWindow(handle: request.handle, frame: anchor.frame, framePid: anchor.framePid, context: context) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): windows = admitted
        }
        let identity: (identityLimits: MacAXLimits, identityRead: MacAXRead, identityScoped: MacAXRead, identityPercept: MacLookPercept)
        switch await readActIdentity(body, handle: request.handle, frame: anchor.frame, framePid: anchor.framePid, context: context) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): identity = admitted
        }
        let resolved: (live: MacLookAffordance, target: MacAXActTarget)
        switch await resolveActTarget(entry: anchor.entry, handle: request.handle, frame: anchor.frame, framePid: anchor.framePid,
                                actWindow: windows.actWindow, identityScoped: identity.identityScoped, identityPercept: identity.identityPercept,
                                verb: request.verb, context: context) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): resolved = admitted
        }
        let entries = MacLookFrame.entries(from: identity.identityPercept)
        let fresh: (entrySecret: Bool, entry: MacLookFrameEntry)
        switch refreshActEntry(anchor.entry, handle: request.handle, target: resolved.target, entries: entries) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): fresh = admitted
        }
        let panel = [.goToFolder, .type].contains(request.verb) || request.verb == .click && resolved.target.role == kAXButtonRole
            ? filePanel(holding: resolved.target, context: context) : nil
        let folder: URL?
        switch folderAsked(request, panel: panel) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let asked): folder = asked
        }
        if let restore = context.textRestore, resolved.target.handle != restore.targetHandle {
            return .refused(injectionRefusal(action: "act", error: "restore_target_changed", status: 409, extra: ["effects": .string("none")]))
        }
        if request.after != nil {
            guard !fresh.entrySecret, !fresh.entry.ambiguous,
                  resolved.target.role == "AXTextField", turn.macContinuation?.isPending != true else {
                return .refused(injectionRefusal(action: "act", error: "reversible_text_target_required", status: 409,
                    extra: ["effects": .string("none"), "guidance": .string("Use an unambiguous, non-secret AXTextField. Continuations are unavailable for deeds.")]))
            }
            let nodes = identity.identityScoped.snapshot.nodes
            guard let node = nodes.first(where: { $0.path == resolved.live.path }),
                  let prior = resolved.target.value, prior.utf8.elementsEqual((node.attributes.value ?? "").utf8),
                  Self.deedTextIsReadable(prior, at: node, in: nodes) else {
                return .refused(injectionRefusal(action: "act", error: "reversible_text_baseline_unavailable", status: 409,
                    extra: ["effects": .string("none")]))
            }
            guard let text = request.text, Self.deedTextIsReadable(text, at: node, in: nodes) else {
                return .refused(injectionRefusal(action: "act", error: "reversible_text_replacement_unreadable", status: 409,
                    extra: ["effects": .string("none")]))
            }
        }

        let answer: MacActAnswer?
        switch resolveActAnswer(request, frame: anchor.frame, identityScoped: identity.identityScoped,
                                identityPercept: identity.identityPercept, context: context) {
        case .refused(let refusal): return .refused(refusal)
        case .admitted(let admitted): answer = admitted
        }

        let baseline = actEffectBaseline(body, started: started, frame: anchor.frame, framePid: anchor.framePid, actWindow: windows.actWindow,
            identityLimits: identity.identityLimits, identityRead: identity.identityRead, identityScoped: identity.identityScoped,
            identityPercept: identity.identityPercept, entries: entries)
        let loop = MacClosedLoopAct(body: body, started: started, request: request, entry: fresh.entry,
            frame: anchor.frame, framePid: anchor.framePid, actWindows: windows.actWindows, actWindow: windows.actWindow,
            identityScoped: identity.identityScoped, live: resolved.live, target: resolved.target, panel: panel, folder: folder,
            entrySecret: fresh.entrySecret, effectAffordanceCap: baseline.effectAffordanceCap, effectBefore: baseline.effectBefore)
        loop.answer = answer
        return .admitted(loop)
    }

    func handleAct(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let started = now()
        let loop: MacClosedLoopAct
        switch await admitAct(body, started: started, turn: turn, context: context) {
        case .refused(let refusal): return refusal.recording(["effects": .string("none")])
        case .admitted(let admitted): loop = admitted
        }
        let stop = loop.after == nil ? nil : context.textDeedStop ?? ChatCancelFlag.stop(on: turn)
        if loop.verb == .scroll, let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
           let element = (accessibilityActSource(context: context) as? SystemMacAXActSource)?.element(loop.target.handle) {
            loop.scroller = MacScroller.capture(source: source, element: element, horizontal: loop.direction.isHorizontal, context: context)
        }
        if loop.verb == .click, let panel = loop.panel, panel.saves, panel.commits {
            loop.saving = await MacSavedFile.aim(window: nil, panel: panel, pid: loop.framePid, turn: turn, context: context)
        }
        defer { loop.observation?.stop() }
        if let refusal = installActObserver(loop) { return refusal }
        if [.click, .doubleClick, .rightClick, .open, .dismiss].contains(loop.verb) {
            loop.surface = MacWindowSurface(loop.actWindow.identity, context: context)
            if loop.verb != .dismiss { loop.listed = MacWindowSurface.listed(loop.framePid, context) }
        }

        let textBeforeInput = loop.verb == .type ? accessibilityActSource(context: context).reread(loop.target, context: context)?.value : nil
        let performedAt = now()
        let expect: MacBodyNerve.ExpectationKind = loop.verb == .dismiss ? .dismiss : loop.folder != nil ? .sheet : .elementOrSurface
        let keyed = loop.verb == .focus || loop.folder != nil || loop.body["keystrokes"] == .bool(true)
        let held = await MacBodyNerve.holding(loop.actWindow.identity, turn: turn, context: context, expect: expect) {
            await context.keyed(keyed) { () -> (MacActPerformed, Int, MacAXLimits)? in
                guard var performed = await actuateAct(loop, turn: turn, context: context.with(\.textDeedStop, stop)) else { return nil }
                let (effectWaitMs, limits) = await settleActEffect(loop, performed: performed, textBeforeInput: textBeforeInput,
                    performedAt: performedAt, context: context)
                if performed.erredAfterSending {
                    loop.settledVerdict = loop.settledVerdict.afterAnError
                    if loop.settledVerdict.status == "acted" {
                        performed.ok = true
                        performed.error = nil
                    }
                }
                return (performed, effectWaitMs, limits)
            }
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
