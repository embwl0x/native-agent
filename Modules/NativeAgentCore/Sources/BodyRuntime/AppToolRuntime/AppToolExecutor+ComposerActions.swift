import SenseCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `AppToolExecutor+ComposerActions.swift` | Read and act on a held composer |

extension AppToolExecutor {
    @MainActor
    func composerRead(sessionId: String, turn: Turn) async -> JSONValue {
        guard let appModel = quietHost() else {
            return ChatToolOutcome.refusedBeforeRunning(Self.interactionFailure(
                "app_window_unavailable",
                "The app's own composer is not available in this process."
            ))
        }
        var body = await appModel.composerState(sessionId: sessionId, turn: turn)
        if body["status"] == nil { body["status"] = .string("ok") }
        body["target"] = .string("composer")
        body["verb"] = .string("read")
        body["note"] = .string(
            "Read from the live composer's own state in process — no accessibility round "
            + "trip, and nothing was brought forward or clicked.")
        return .object(body)
    }

    @MainActor
    func runComposerAction(
        verb: String, input: [String: JSONValue], surface: String, host appModel: any QuietToolHost, turn: Turn
    ) async -> JSONValue {
        let sessionId = JSONValue.trimmedStringOrEmpty(input["session_id"])
        let posture: QuietPosture?
        let attachments: [URL]
        switch await composerGate(verb: verb, input: input, host: appModel, turn: turn) {
        case .failure(let refusal): return refusal.answer
        case .success(let ready): (posture, attachments) = ready
        }
        let reachesUser: Bool
        do { reachesUser = try await Self.reachesUser(surface: surface, fullMac: posture?.name == Self.fullMacModeName,
                                               dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn) }
        catch { return ChatToolOutcome.failure(error: error, tool: "interaction_act", effects: ToolFailureError.Effects.none) }
        let outcome = await appModel.runComposer(
            verb: verb,
            value: JSONValue.trimmedStringOrEmpty(input["value"]),
            choice: JSONValue.trimmedStringOrEmpty(input["choice"]),
            sessionId: sessionId,
            attachments: attachments,
            reachesUser: reachesUser,
            turnSessionId: JSONValue.trimmedStringOrEmpty(input["__session_id"]), turn: turn
        )
        if let refusal = Self.composerFailure(outcome, verb: verb) { return refusal }
        if verb == "set_page" {
            let navigation = outcome.navigation
            return .object(["status": .string(outcome.status), "changed": .bool(outcome.changed),
                            "detail": .string(outcome.detail),
                            "_page_observation": .object(Self.pageObservation(navigation))])
        }
        if verb == "show_pane", JSONValue.trimmedStringOrEmpty(input["value"]) == "table" {
            return .object(["status": .string(outcome.status), "target": .string("table"), "verb": .string(verb),
                            "changed": .bool(outcome.changed), "detail": .string(outcome.detail)])
        }
        // Receipt state comes from the live composer owner so tool results agree with chat page reads.
        var body = await appModel.composerState(sessionId: sessionId, turn: turn)
        body["status"] = .string(outcome.status)
        body["target"] = .string("composer")
        body["verb"] = .string(verb)
        body["element"] = .string(outcome.element)
        body["changed"] = .bool(outcome.changed)
        body["detail"] = .string(outcome.detail)
        if let posture { body["trust_mode"] = .string(posture.name) }
        body["surface"] = .string(surface)
        body["decided_by"] = .string("agent")
        body["note"] = .string(
            "Worked in process through the same action the composer's own control takes, so the "
            + "window shows it now. No accessibility round trip, nothing brought forward, and no "
            + "click was synthesized.")
        return .object(body)
    }

    private static func pageObservation(_ navigation: NavigationReceipt?) -> [String: JSONValue] {
        func location(_ page: String, item: String?) -> JSONValue {
            .object(["page": .string(page), "item": item.map(JSONValue.string) ?? .null])
        }
        var fields: [String: JSONValue] = [:]
        let expected = navigation?.destination
        let expectedItem = expected?.page == "chat" ? expected?.session : expected?.item
        if let expected { fields["expected"] = location(expected.page, item: expectedItem) }
        guard let scene = navigation?.landed, scene.mounted, let seen = scene.destination, let expected else {
            fields["reason"] = .string(navigation?.reason ?? "The mounted destination could not be read.")
            return fields
        }
        let seenItem = seen.page == "chat" ? scene.selectedSession.flatMap { $0.isEmpty ? nil : $0 } : seen.item
        fields["seen"] = location(seen.page, item: seenItem)
        fields["scene_id"] = .string(scene.id.uuidString)
        if let reason = navigation?.reason {
            fields["reason"] = .string(reason)
        } else if expected.page == seen.page, expectedItem != nil, seenItem == nil {
            fields["reason"] = .string("The mounted page did not identify its item.")
        } else {
            fields["matches"] = .bool(expected.page == seen.page && (expectedItem == nil || expectedItem == seenItem))
        }
        return fields
    }

    @MainActor
    func composerRefusal(verb: String, input: [String: JSONValue], surface: String, host: any QuietToolHost, turn: Turn) async -> JSONValue? {
        let posture: QuietPosture?
        switch await composerGate(verb: verb, input: input, host: host, turn: turn) {
        case .failure(let refusal): return refusal.answer
        case .success(let ready): posture = ready.0
        }
        let reachesUser: Bool
        do { reachesUser = try await Self.reachesUser(surface: surface, fullMac: posture?.name == Self.fullMacModeName,
                                               dataRoot: host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn) }
        catch { return ChatToolOutcome.failure(error: error, tool: "interaction_act", effects: ToolFailureError.Effects.none) }
        return await host.composerFence(
            verb: verb, value: JSONValue.trimmedStringOrEmpty(input["value"]), sessionId: JSONValue.trimmedStringOrEmpty(input["session_id"]),
            reachesUser: reachesUser,
            turnSessionId: JSONValue.trimmedStringOrEmpty(input["__session_id"]), turn: turn
        ).flatMap { Self.composerFailure($0, verb: verb) }
    }

    /// check_updates needs no posture; other composer calls carry checked posture and fenced attachments.
    @MainActor
    private func composerGate(
        verb: String, input: [String: JSONValue], host: any QuietToolHost, turn: Turn
    ) async -> Result<(QuietPosture?, [URL]), GateRefusal> {
        let dataRoot = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        var posture: QuietPosture?
        if verb != "check_updates" {
            guard let fresh = await Self.freshQuietPosture(dataRoot: dataRoot) else {
                return .failure(GateRefusal(answer: Self.interactionFailure(
                    "trust_mode_unreadable",
                    "The saved Trust policy does not say which mode this Mac is in, so nothing is "
                    + "changed. The user can set the mode in Trust."
                )))
            }
            guard fresh.changesAllowed else {
                return .failure(GateRefusal(answer: Self.interactionFailure(
                    "trust_mode_read_only",
                    "Working the composer is a write, and \(fresh.name) is the posture that changes "
                    + "nothing at all — the user's standing choice, and only they lift it.",
                    extra: ["trust_mode": .string(fresh.name)]
                )))
            }
            posture = fresh
        }
        var attachments: [URL] = []
        for raw in Self.attachmentPaths(input["attachments"]) {
            switch await SwiftNativeSecurityCenter.fencedAttachment(raw, dataRoot: dataRoot, turn: turn) {
            case .success(let file): attachments.append(file)
            case .failure(let refusal):
                return .failure(GateRefusal(answer: Self.interactionFailure(
                    refusal.reason, refusal.detail,
                    extra: ["target": .string("composer"), "verb": .string(verb), "attachment": .string(raw)]
                )))
            }
        }
        return .success((posture, attachments))
    }

    private static func composerFailure(_ outcome: QuietComposerOutcome, verb: String) -> JSONValue? {
        outcome.refusal.map { refusal in
            interactionFailure(
                refusal.reason, refusal.detail,
                extra: [
                    "target": .string("composer"),
                    "verb": .string(verb),
                    "element": .string(outcome.element),
                    "effects": .string(refusal.effects.rawValue),
                    "remedy": outcome.remedy ?? .null,
                ]
            )
        }
    }

    private static func attachmentPaths(_ value: JSONValue?) -> [String] {
        switch value {
        case .string(let one)?: return [one].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        case .array(let many)?: return many.map(JSONValue.trimmedStringOrEmpty).filter { !$0.isEmpty }
        default: return []
        }
    }
}
