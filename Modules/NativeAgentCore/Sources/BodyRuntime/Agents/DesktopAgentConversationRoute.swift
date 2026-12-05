import Foundation
import AppKit
import CoreFoundation
import DeskCore
import MindCore
import NativeAgentCore
import MacNerves
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `DesktopAgentConversationRoute.swift` | Desktop courier turn admission, constrained dispatch and retained send settlement. |

/// Desktop operators use ordinary gated Mac tools and own no transcript or agent. Send-only contacts answer through authenticated inbound messaging, never
/// screen scraping.
public actor DesktopAgentConversationRoute {
    let engine: NativeAgentEngine.Reference
    private let dataRoot: URL

    init(engine: NativeAgentEngine.Reference, dataRoot: URL) { self.engine = engine; self.dataRoot = dataRoot }

    private struct CourierInstructions: Codable, Sendable {
        let replyInstruction: String
        let procedure: String
    }

    /// The user's send goes now; the agent's own runs only while the user is away, otherwise (or when the user takes the desktop before anything
    /// was typed) it is held in its conversation's queue, holding nothing, and goes when the Mac is free.
    public func run(turn: Turn, work: ChatTurnWork, mac: MacOperationContext, plan: [String: JSONValue], inner: SwiftToolDispatcher,
        surface: String, conversation: AgentConversationContext, parts: Parts.Invocation) async -> JSONValue {
        let agent = plan["agent"]?.stringValue ?? "unknown"
        let text = plan["requested_text"]?.stringValue ?? ""
        let person = DesktopLane.askedByUser(turn)
        if !person, DesktopLane.personHere {
            return await Self.held(agent, text: text, conversation: conversation, detail: MacAttentionSessionStore.userUsingMac)
        }
        let ticket: DesktopLane.Ticket
        switch await DesktopLane.shared.admit(person: person) {
        case .admitted(let admitted): ticket = admitted
        case .cancelled: return Self.stopped(agent, app: "the app", stage: "waiting for the desktop", typed: false, submitted: false, why: "Stopped.")
        case .busy:
            return result(agent, "busy", "Another operation is driving the desktop right now; this message has not started. Send again when it finishes.")
        case .superseded: return Self.supersededSend(agent)
        }
        let output = await DesktopLane.shared.operate(ticket) {
            await self.operate(turn: turn, work: work, mac: mac, plan: plan, inner: inner, surface: surface, lane: ticket, parts: parts,
                               operation: conversation.liveTarget?.operationID)
        }
        let yielded = ticket.yieldedUntyped
        if person { return yielded ? Self.supersededSend(agent) : output }
        let untouched: Bool = if case .object(let fields) = output { fields["safe_to_resend"] == .bool(true) } else { false }
        if yielded || (untouched && DesktopLane.personHere) {
            return await Self.held(agent, text: text, conversation: conversation, detail: yielded
                ? "The user asked for the desktop, so this message stepped aside before anything was typed."
                : MacAttentionSessionStore.userUsingMac)
        }
        return output
    }

    static func supersededSend(_ agent: String) -> JSONValue {
        .object(["agent": .string(agent), "transport": .string("desktop"), "status": .string("not_sent"), "sent": .bool(false),
            "completed": .bool(false), "safe_to_resend": .bool(true), "automatic_resend": .bool(false), "detail": .string("""
                Superseded by the user's newer desktop request before anything was typed; nothing was sent and nothing of it waits. Send it again \
                if it is still wanted.
                """)])
    }

    private static func held(_ agent: String, text: String, conversation: AgentConversationContext, detail: String) async -> JSONValue {
        guard !Task.isCancelled, !text.isEmpty, let live = conversation.liveTarget, let row = live.recordID, let operation = live.operationID else {
            return .object(["agent": .string(agent), "status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                "safe_to_resend": .bool(true), "detail": .string(detail)])
        }
        do {
            try await Task.detached {
                try AgentConversationStore(dataRoot: live.dataRoot).holdForMac(id: row, operation: operation, text: text, conversation: nil, detail: detail)
            }.value
            return .object(["agent": .string(agent), "status": .string("held"), "reason": .string("mac_busy"), "sent": .bool(false),
                "completed": .bool(false), "detail": .string(detail + " Waiting for the Mac to be free; it will go then. Do not send it again.")])
        } catch {
            return .object(["agent": .string(agent), "status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                "safe_to_resend": .bool(true), "detail": .string(detail + " Saving the waiting message failed: " + error.localizedDescription)])
        }
    }

    private func operate(turn: Turn, work: ChatTurnWork, mac: MacOperationContext, plan: [String: JSONValue], inner: SwiftToolDispatcher,
        surface: String, lane: DesktopLane.Ticket, parts: Parts.Invocation, operation: String?) async -> JSONValue {
        let agent = plan["agent"]?.stringValue ?? "unknown"
        guard case .object(let target)? = plan["target"], let bundle = target["app_bundle_id"]?.stringValue,
              let label = target["conversation_label"]?.stringValue, !label.isEmpty else {
            return result(agent, "needs_setup", "This desktop contact needs an exact conversation label before it can be operated automatically.")
        }
        guard let requested = plan["requested_text"]?.stringValue, !requested.isEmpty else {
            return result(agent, "needs_setup", "A desktop contact is send-only; this route carries a message or nothing at all.")
        }
        do { try await MacScreenLock.wakeIfCovered(turn: turn, context: mac) } catch {
            return Self.stopped(agent, app: "the app", stage: "waking the screen", typed: false, submitted: false,
                                why: (error as? MacScreenLock.Covered)?.detail ?? "\(error)")
        }
        let instructions: CourierInstructions
        switch await Parts(root: dataRoot).call(id: "desktop-courier",
            input: .object(["agentName": .string(PeerFacingIdentity.agentName)]), invocation: parts, as: CourierInstructions.self) {
        case .success(let value): instructions = value
        case .failure(let error):
            var refusal: [String: JSONValue] = ["status": .string("refused"), "reason": .string(error.code),
                "checker": .string("desktop_courier_entry"), "detail": .string(error.message), "effects": .string("none")]
            if error.code == "door_unavailable" {
                refusal["remedy"] = .object(["kind": .string("correct_arguments"),
                    "instruction": .string("Prepare the desktop courier from its originating app door; nothing was sent.")])
            }
            await ChatToolDispatchTracer.traceUndispatched(turn: turn, tool: "app", input: ["action": .string("authored.desktop-courier")],
                surface: surface, result: .object(refusal), dataRoot: dataRoot)
            return Self.stopped(agent, app: "the app", stage: "preparing the courier instructions",
                typed: false, submitted: false, why: error.localizedDescription)
        }
        let message = requested + "\n\n" + instructions.replyInstruction
        let operatorTools = DesktopConversationTools(mac: mac, inner: inner, execution: work.invocation.callExecution, bundle: bundle, label: label, message: message, lane: lane)
        let task: JSONValue = .object([
            "app_bundle_id": .string(bundle), "conversation_label": .string(label),
            "operation": .string("send"), "message": .string(message)
        ])
        do {
            // Native serialization carries the exact recipient/message data; the editable part owns the procedure, never delivery evidence.
            let client = try engine.resolve().chatClient(tools: operatorTools)
            let prompt = instructions.procedure + "\n" + (try task.serialize(pretty: false))
            let response = try await client.runEphemeralToolTurn(message: prompt, fileAccess: "auto",
                surface: surface, turn: turn, work: work)
            return await operatorTools.project(answer: Self.answer(response.output), agent: agent, operation: operation)
        } catch let incomplete as EphemeralToolTurnIncomplete {
            // A turn that stopped short still has an answer; it is judged only against what this fence saw happen.
            return await operatorTools.project(answer: Self.answer(incomplete.output), agent: agent, operation: operation)
        } catch {
            return await operatorTools.stopped(agent, why: error.localizedDescription)
        }
    }
    private static func answer(_ output: String) -> [String: JSONValue] {
        guard let data = output.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              case .object(let answer)? = try? JSONValue.parse(data) else { return [:] }
        return answer
    }
    static func delivered(_ agent: String, operation: String?) -> JSONValue {
        var result: [String: JSONValue] = [
            "agent": .string(agent), "view": .string("conversation"), "transport": .string("desktop"),
            "status": .string("sent"), "sent": .bool(true), "completed": .bool(false),
            "detail": .string("""
                Delivered to the app's chat: the outgoing message is visible in the verified conversation. Its reply arrives as an inbound message \
                through the agent door, not in this result.
                """),
            "reply_with": .object(["tool": .string("agent_message"), "input": .object(["agent": .string(agent), "text": .string("<your next message>")])])
        ]
        if let operation { result["recipient_evidence"] = MessageFacts.evidence("desktop_outgoing_row", operation) }
        return .object(result)
    }
    /// Typed or submitted text may double-post on resend; report the exact stopping point.
    static func stopped(_ agent: String, app: String, stage: String, typed: Bool, submitted: Bool, why: String) -> JSONValue {
        let reason = why.isEmpty ? "" : " (\(why))"
        let detail = !typed
            ? "Not sent: stopped while \(stage)\(reason). Nothing was typed into \(app), so sending again is safe."
            : !submitted
            ? "Stopped after typing, before submitting\(reason). The text may be sitting in \(app)'s message box; check it before sending again."
            : "Submitted, but the message was not seen in the conversation\(reason). It may have been delivered; do not resend automatically."
        return .object([
            "agent": .string(agent), "transport": .string("desktop"),
            "status": .string(typed ? "outcome_unknown" : "unavailable"),
            "stage": .string(!typed ? stage : submitted ? "verifying the sent message" : "submitting"),
            "sent": submitted ? .null : .bool(false), "safe_to_resend": .bool(!typed),
            "completed": .bool(false), "automatic_resend": .bool(false), "detail": .string(detail)
        ])
    }
    private func result(_ agent: String, _ status: String, _ detail: String) -> JSONValue {
        .object(["agent": .string(agent), "status": .string(status), "detail": .string(detail), "completed": .bool(false), "automatic_resend": .bool(false)])
    }
}
