import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import AppKit
import ApplicationServices
import SenseCore
import NativeAgentShared
// Blueprint: | `MacFourVerbs+Repeat.swift` | Repeat planning, attention lease, delivery and readback across attempts |

extension MacFourVerbs {
    final class KeyBurst: Sendable {
        private let remaining: Mutex<Int>
        private let insertion = Mutex<String?>(nil)
        var expectedText: String? { insertion.withLock { $0 } }

        init(count: Int) { remaining = Mutex(count) }

        func captureInsertion(chords: [MacKeyChord], source: any MacAXActSource, context: MacOperationContext) {
            let count = remaining.withLock { count in
                defer { count = 0 }
                return count
            }
            guard count > 0, let before, !before.focusSecure, let pid = before.pid,
                  let focus = before.inputFocus, let native = focus.element, let path = before.focusPath,
                  before.nativeTargets[path]?.identity == native, let field = before.percept?.affordances.first(where: { $0.path == path }),
                  MacActClosedLoop.canType(role: field.role), !field.secret, !MacLookFrame.withheld(field.valueJSON),
                  !MacLookFrame.withheld(field.labelJSON), field.enabled != false, source is SystemMacAXActSource else { return }
            var text = ""
            for chord in chords {
                switch chord.source.lowercased() {
                case "space", "spacebar": text += " "
                case "plus": text += "+"
                default:
                    guard chord.source.count == 1 else { return }
                    text += chord.source
                }
            }
            guard !text.isEmpty, MacAXWindowIdentity.Focus.read(pid: pid, context: context) == focus else { return }
            let expected = MacAXExecutionLane.sync { () -> String? in
                guard MacControl.readableEditor(native, role: field.role, context: context),
                      let value = MacAXAttributeRead.copyRaw(native.element, kAXValueAttribute, context: context) as? String,
                      !MacScreenViewBuilder.isSecretField(role: field.role, subrole: field.subrole, label: field.label, value: value),
                      let range = MacAXAttributeRead.copyTextRange(native.element, context: context),
                      NSMaxRange(range) <= value.utf16.count else { return nil }
                return (value as NSString).replacingCharacters(in: range, with: String(repeating: text, count: count))
            }
            insertion.withLock { $0 = expected }
        }

        private let sighting = Mutex<Sighted?>(nil)
        private let focus = Mutex<MacAXWindowIdentity.Focus?>(nil)
        var windowlessFocus: MacAXWindowIdentity.Focus? {
            get { focus.withLock { $0 } }
            set { focus.withLock { $0 = newValue } }
        }
        var initial: Sighted? {
            get { sighting.withLock { $0 } }
            set { sighting.withLock { $0 = newValue } }
        }

        var before: Sighting? {
            guard case .seen(let seen)? = initial else { return nil }
            return seen
        }
    }

    struct RepeatPlan {
        let requestedInput: Int
        let requested: Int
        let accepted: Int
        let attempts: Int
        let pause: Double

        init(requestedInput: Int, seconds: Double?, interval: Double?) {
            self.requestedInput = requestedInput
            requested = max(1, requestedInput)
            accepted = min(requested, MacFourVerbs.maximumActRepeats)
            pause = max(0, min(interval ?? 0, MacFourVerbs.maximumActIntervalSeconds))
            let perAttemptBudget = max(0, min(seconds ?? 0, 10)) + pause
            let durationBound = perAttemptBudget > 0
                ? max(1, Int(min(Double(accepted), MacFourVerbs.maximumActBurstSeconds / perAttemptBudget)))
                : MacFourVerbs.maximumActRepeats
            attempts = min(accepted, durationBound)
        }
    }

    func repeatAct(_ plan: RepeatPlan, verb rawVerb: String, target: String, holding: String?, button: String?,
                   turn: Turn, context: MacOperationContext,
                   attempt send: (BurstAttention?, MacOperationContext) async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        let requested = plan.requested, attempts = plan.attempts, pause = plan.pause
        let name = Self.parseVerb(rawVerb).0
        let keys = name == "key" || (name == "press" && Self.pressMeansKey(target))
            || (name == "hold" && Self.keySpec(target) != nil)
        let keyBurst = keys ? KeyBurst(count: context.actAfter == nil && attempts == requested ? attempts : 0) : nil
        let burstContext = context.with(\.keyBurst, keyBurst)
        let attention: BurstAttention
        switch await beginBurstAttention(turn: turn, context: burstContext) {
        case .success(let lease): attention = lease
        case .failure(let message):
            return MacFourVerbsReply(
                ok: false,
                text: "I couldn't start a continuous act safely. \(message)",
                detail: ["error": .string(message.hasPrefix("human_takeover:") ? message : "continuous_attention_unavailable")]
            )
        }
        let burstStartedAt = clock.monotonicSeconds()
        var completed = 0
        var delivery = InputDelivery()
        var visiblyVerified = 0
        var sighted = 0
        var insertionVerified = false
        var runtimeLimited = false
        var finalReply: MacFourVerbsReply?
        var recordErrors: [String] = []
        for attempt in 1...attempts {
            guard !Task.isCancelled else { break }
            if attempt > 1,
               clock.monotonicSeconds() - burstStartedAt >= Self.maximumActBurstSeconds {
                runtimeLimited = true
                break
            }
            supplementalSource?.clearActPicture()
            context.actAfter?.last = nil
            let reply = await settledBySight(await send(attention, burstContext), context: burstContext)
            finalReply = reply
            if let failed = Self.string(reply.detail["operation_record_error"]) { recordErrors.append("attempt \(attempt): \(failed)") }
            delivery.add(reply.detail)
            guard reply.ok else { break }
            completed += 1
            if Self.string(reply.detail["verification"]) == MotorVerificationState.satisfied.rawValue {
                visiblyVerified += 1
            }
            if [MotorVerificationState.satisfied, .notRequired].map(\.rawValue).contains(Self.string(reply.detail["verification"]) ?? "") {
                sighted += 1
            }
            if attempt < attempts, pause > 0 {
                let elapsed = max(0, clock.monotonicSeconds() - burstStartedAt)
                let remaining = max(0, Self.maximumActBurstSeconds - elapsed)
                guard remaining > 0 else {
                    runtimeLimited = true
                    break
                }
                await clock.sleep(seconds: min(pause, remaining))
            }
        }
        if let keyBurst, let reply = finalReply {
            finalReply = await observeKeys(keyBurst, reply: reply, completed: completed, plan: plan,
                emitted: delivery.emitted, visiblyVerified: visiblyVerified, sighted: &sighted,
                insertionVerified: &insertionVerified, turn: turn, context: context)
        }
        let release = attention.owned ? await settlementDispatch(action: "attention", body: [
            "mode": .string("stop"), "session": .string(attention.session),
        ], turn: turn, context: context) : nil

        guard let finalReply else {
            return MacFourVerbsReply(
                ok: false,
                text: "The repeated act was cancelled before the first attempt.",
                detail: ["error": .string("cancelled"),
                         "attention_release": release?.toJSON(readContent: context.readContent) ?? .null]
            )
        }
        var detail = finalReply.detail
        if !recordErrors.isEmpty { detail["operation_record_error"] = .string(recordErrors.joined(separator: "; ")) }
        delivery.publish(into: &detail, includeZero: keys)
        if (delivery.emitted > 0 || delivery.delivered || delivery.attempted), !finalReply.ok || completed < attempts {
            if detail["execution"] == .string("not_run") { detail.removeValue(forKey: "execution") }
            detail["effects_may_have_occurred"] = .bool(true)
            if detail["effects"] == .string("none") { detail["effects"] = .string("unknown") }
        }
        if attention.owned {
            detail["attention_release"] = release?.toJSON(readContent: context.readContent) ?? .object([
                "error": .string("attention_release_unavailable"), "session": .string(attention.session)])
        }
        detail["repeat_requested"] = .int(Int64(requested))
        detail["repeat_requested_input"] = .int(Int64(plan.requestedInput))
        detail["repeat_accepted"] = .int(Int64(plan.accepted))
        detail["repeat_planned"] = .int(Int64(attempts))
        detail["repeat_completed"] = .int(Int64(completed))
        detail["repeat_visibly_verified"] = .int(Int64(visiblyVerified))
        detail["repeat_stopped_early"] = .bool(completed < requested)
        let elapsed = max(0, clock.monotonicSeconds() - burstStartedAt)
        detail["repeat_elapsed_seconds"] = .double(elapsed)
        detail["repeat_runtime_limited"] = .bool(runtimeLimited)
        if let holding { detail["holding"] = .string(holding) }
        if let button { detail["button"] = .string(button) }
        let insertionNote = "The field holds exactly what the keys typed."
        if insertionVerified {
            detail.merge(MacActClosedLoop.ActClassification(status: "acted", note: insertionNote).receipt) { _, new in new }
            detail["repeat_visibly_verified"] = nil
        } else if completed == attempts, visiblyVerified == completed {
            detail["verified"] = .bool(true)
            detail["verification"] = .string(MotorVerificationState.satisfied.rawValue)
            detail["verification_evidence"] = .string("effect_readback_for_every_burst_attempt")
        } else if completed == attempts, sighted == completed {
            detail["status"] = .string("acted")
            detail["verification"] = .string(MotorVerificationState.notRequired.rawValue)
            detail["verified"] = nil
            detail["verification_evidence"] = nil
        } else if finalReply.ok {
            detail["verified"] = .bool(false)
            detail["verification"] = .string(MotorVerificationState.unverified.rawValue)
            detail.removeValue(forKey: "verification_evidence")
        }

        let hardCapNote = plan.accepted < requested
            ? " The \(Self.maximumActRepeats)-attempt safety cap limited this burst before execution."
            : ""
        let durationNote = attempts < plan.accepted
            ? " The 30-second safety bound limited this burst to \(attempts)."
            : ""
        let runtimeNote = runtimeLimited
            ? " The 30-second runtime boundary stopped the burst before another attempt."
            : ""
        let proof: String
        if insertionVerified {
            proof = insertionNote
        } else if context.actAfter != nil, completed == requested {
            proof = ""
        } else if completed == 0 {
            proof = "No attempt completed."
        } else if visiblyVerified == completed {
            proof = "Every completed attempt showed its effect."
        } else if completed == attempts, sighted == completed {
            proof = ""
        } else {
            proof = "\(visiblyVerified) showed their effect; \(completed - visiblyVerified) are not known to have worked."
        }
        let action = completed == attempts ? "Completed" : "Stopped after"
        let lead = "\(action) \(completed)/\(requested) requested attempts. \(proof)\(hardCapNote)\(durationNote)\(runtimeNote)"
        return MacFourVerbsReply(ok: finalReply.ok && completed == attempts, text: lead + "\n" + finalReply.text, detail: detail)
    }

    private func observeKeys(_ keyBurst: KeyBurst, reply: MacFourVerbsReply, completed: Int, plan: RepeatPlan,
                             emitted: Int64, visiblyVerified: Int, sighted: inout Int, insertionVerified: inout Bool,
                             turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        guard keyBurst.initial != nil,
           emitted > 0 || Self.worldChangedRefusals.contains(Self.string(reply.detail["error"]) ?? "")
               || Self.string(reply.detail["error"])?.hasPrefix("scene_changed:") == true,
           !Task.isCancelled, !context.expired,
           Self.string(reply.detail["error"])?.hasPrefix("human_takeover:") != true, reply.detail["error"] != .string(MacControl.personActive),
           context.driver?.allowsInput(context: context) != false else { return reply }
        let before = keyBurst.before
        let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
        let after = await sight(part: nil, observed: capture, turn: turn,
            context: context.with(\.observingActResult, true))
        if completed == plan.requested, reply.ok, let expected = keyBurst.expectedText,
           case .seen(let seen) = after, let before, let focus = before.inputFocus, let pid = before.pid,
           seen.pid == pid, seen.inputFocus == focus, !seen.focusSecure,
           before.window.map({ $0.holds(seen.window?.document) }) ?? (seen.window?.document == nil), let path = seen.focusPath,
           !Task.isCancelled, !context.expired, context.driver?.allowsInput(context: context) != false,
           let editor = capture.editorValue(at: path, confirming: expected, context: context), editor.shown,
           editor.native == focus.element {
            insertionVerified = true
        }
        completedObservation(after, before: before, verified: emitted == 0 || insertionVerified || visiblyVerified == completed && reply.ok && completed > 0,
            turn: turn, context: context)
        var detail = reply.detail
        let text: String
        switch after {
        case .seen(let seen):
            detail["observed_after"] = .bool(true)
            let saw = Self.saw(before: before, after: seen)
            detail["saw"] = .string(saw.rawValue)
            if completed == plan.attempts, Self.judgedBySight(&detail, saw: saw) { sighted = completed }
            text = "\n" + seen.render
        case .blind(let failure):
            detail["observed_after"] = .bool(false)
            text = "\n" + failure.text
        }
        return MacFourVerbsReply(ok: reply.ok, text: reply.text + text, detail: detail)
    }

    static let maximumActRepeats = 12
    static let maximumActIntervalSeconds = 2.0
    static let maximumActBurstSeconds = 30.0

    struct BurstAttention: Sendable {
        let session: String
        let userSequence: Int64
        let owned: Bool
    }

    enum BurstAttentionStart {
        case success(BurstAttention)
        case failure(String)
    }

    private func beginBurstAttention(turn: Turn, context: MacOperationContext) async -> BurstAttentionStart {
        func lease(from result: MacControlResult, owned: Bool) -> BurstAttention? {
            guard result.ok else { return nil }
            let output = Self.object(result.output)
            let attention = Self.object(output["attention"])
            guard let session = Self.string(attention["session"]),
                  let userSequence = Self.int(attention["user_sequence"]),
                  Self.bool(attention["yield_required"]) != true,
                  Self.bool(attention["refresh_required"]) != true else { return nil }
            return BurstAttention(session: session, userSequence: userSequence, owned: owned)
        }

        do {
            let status = try await host.dispatch(action: "attention", body: ["mode": .string("status")], turn: turn, context: context)
            if Self.bool(Self.object(status.output)["active"]) == true {
                guard let current = lease(from: status, owned: false) else {
                    return .failure(Self.bool(Self.object(Self.object(status.output)["attention"])["yield_required"]) == true
                        ? MacAttentionSessionStore.driverRefusal(context: context)
                        : "The existing attention session needs a fresh observation first.")
                }
                return .success(current)
            }
            let startContext: MacOperationContext
            if let burst = context.keyBurst {
                startContext = context.with(\.attentionSight, { context in
                    let initial = await self.sight(part: nil, turn: turn, context: context)
                    burst.initial = initial
                    return burst.before?.viewID
                })
            } else { startContext = context }
            let started = try await host.dispatch(action: "attention", body: [
                "mode": .string("start"),
                "duration_seconds": .int(Int64(Self.maximumActBurstSeconds)),
            ], turn: turn, context: startContext)
            guard let created = lease(from: started, owned: true) else {
                var cause = Self.bool(Self.object(Self.object(started.output)["attention"])["yield_required"]) == true
                    ? MacAttentionSessionStore.driverRefusal(context: context)
                    : "The Mac's bounded human-takeover observer did not become ready."
                if let session = Self.string(Self.object(started.output)["requested_session"]) {
                    let release = await settlementDispatch(action: "attention", body: ["mode": .string("stop"), "session": .string(session)], turn: turn,
                        context: context)
                    if release?.ok != true { cause += " Attention release failed: " + (release?.error ?? "no settlement result") }
                }
                return .failure(cause)
            }
            return .success(created)
        } catch {
            return .failure("The human-takeover observer refused: \(error).")
        }
    }

    static func addAttention(_ attention: BurstAttention?, to body: inout [String: JSONValue]) {
        guard let attention else { return }
        body["attention_session"] = .string(attention.session)
        body["attention_user_sequence"] = .int(attention.userSequence)
    }
}
