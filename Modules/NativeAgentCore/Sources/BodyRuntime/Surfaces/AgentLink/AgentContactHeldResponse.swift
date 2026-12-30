import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentContactHeldResponse.swift` | Contact messages and late answers claimed for one response, settled only after its write. |

struct AgentContactHeldResponse: Sendable {
    private struct Address: Codable {
        let owner: String
        let conversation: String
        let name: String?
        let read: AgentReplyRead
        var claim: String?
    }

    private static let run = UUID().uuidString

    private struct Pickup: Sendable {
        let key: String
        let address: String
        let claim: String
        let direct: Bool
        let record: (@Sendable () -> Void)?
    }

    private let owner: String?
    private let root: URL
    private let conversation: String
    let settle: @Sendable (Bool) -> Void
    let mcp: NativeAgentMCPWire.Held

    init(principal: AgentBridgePrincipal, dataRoot: URL, via door: String, conversation: String? = nil,
         reading request: String? = nil) throws {
        let conversation = conversation ?? principal.conversationID(protocolName: "mcp") ?? ""
        self.conversation = conversation
        root = dataRoot
        owner = principal.peerID
        guard let peer = principal.peerID else { mcp = ([], 0); settle = { _ in }; return }
        let store = AgentConversationStore(dataRoot: dataRoot)
        let drain = try store.drainHeld(peer: peer, conversation: conversation,
            name: principal.displayName ?? principal.id, via: door) {
            NativeAgentMCPWire.heldFits(Self.messages($0, conversation: conversation))
        }
        var messages = Self.messages(drain.taken, conversation: conversation)
        var remaining = drain.remaining
        let asked = Asked.at(dataRoot)
        var picked: [Pickup] = []
        do {
            let available = try asked.heldAnswers(owner: principal.id, unclaimedIn: Self.run)
            let rows = available.isEmpty ? [] : try store.recordsUnlocked()
            let agent = "peer:" + peer
            for item in available {
                do {
                    var address: Address = try Asked.value(item.address)
                    let read = address.read
                    address.claim = Self.run + ":" + UUID().uuidString
                    let claim = try Asked.text(address)
                    if read.request == request {
                        if try asked.changePickup(key: item.key, from: item.address, to: claim) {
                            picked.append(Pickup(key: item.key, address: item.address, claim: claim, direct: true, record: nil))
                        }
                        continue
                    }
                    let name = AgentConversationStore.takenName(conversation, agent: agent, in: rows)
                    if let named = address.name {
                        guard name?.caseInsensitiveCompare(named) == .orderedSame else { continue }
                    } else {
                        let named = AgentConversationStore.takenName(address.conversation, agent: agent, in: rows)
                        guard try AgentConversationStore.reaches(address.conversation, named: named != nil, caller: conversation, peerID: peer) else { continue }
                    }
                    guard let row = try asked.row(.task, item.key) else { throw AgentContactFailure.missing }
                    let task = try AgentContactTask(row, in: asked)
                    guard task.owner == principal.id, task.state == .completed,
                          AgentContactTask.key(id: task.id, owner: task.owner) == item.key,
                          NativeAgentA2AWire.locator(task.id)?.request == read.request else { throw AgentContactFailure.missing }
                    guard !task.hasExpiredReplyPayload, try DataRootLife.isCurrent(task.lifeID, in: dataRoot),
                          task.answeredHeldSend == nil, task.toolResult?.objectValue?["silence"] == nil else {
                        try asked.changePickup(key: item.key, from: item.address)
                        continue
                    }
                    let label = address.name ?? AgentConversationStore.heldName(address.conversation, agent: agent,
                        contact: principal.displayName ?? peer, in: rows)
                    var message = ["at": NativeTimestampFormat.plainZulu(task.updated), "text": task.text,
                        "conversation_id": read.session, "conversation_name": label, "request_id": read.request]
                    if task.parts.contains(where: \.isAttachment) || task.replyRecovery != nil {
                        message["read_with"] = read.instruction
                    }
                    let whole = !task.steered && !task.text.isEmpty && NativeAgentMCPWire.heldFits([message])
                    if task.steered {
                        message["text"] = task.detail ?? "The agent read this during another turn."
                        message["read_with"] = task.answeringRead(door: read.door)?.instruction
                    } else if !whole {
                        message["text"] = task.detail ?? "The result is ready. Read it with \(read.instruction)."
                        message["read_with"] = read.instruction
                    }
                    guard NativeAgentMCPWire.heldFits(messages + [message]) else { remaining += 1; continue }
                    guard try asked.changePickup(key: item.key, from: item.address, to: claim) else { continue }
                    picked.append(Pickup(key: item.key, address: item.address, claim: claim,
                        direct: false, record: whole ? task.answerReceipt(dataRoot) : nil))
                    messages.append(message)
                } catch {
                    nativeLog("Held contact answer %@ waits: %@", item.key, error.localizedDescription)
                }
            }
        } catch {
            drain.settle(false)
            throw error
        }
        mcp = (messages.sorted { ($0["at"] ?? "") < ($1["at"] ?? "") }, remaining)
        settle = { [picked] written in
            drain.settle(written)
            for item in picked {
                do {
                    guard try asked.changePickup(key: item.key, from: item.claim, to: written && !item.direct ? nil : item.address),
                          written else { continue }
                    item.record?()
                } catch { nativeLog("Contact answer delivery %@ uncertain: %@", item.key, error.localizedDescription) }
            }
        }
    }

    func keep(_ read: AgentReplyRead, taskID: String) throws -> Bool {
        guard let owner else { return false }
        let rows = try AgentConversationStore(dataRoot: root).recordsUnlocked()
        let name = AgentConversationStore.takenName(conversation, agent: "peer:" + owner, in: rows)
        let address = Address(owner: owner, conversation: conversation, name: name, read: read)
        try Asked.at(root).holdAnswer(key: AgentContactTask.key(id: taskID, owner: owner), address: Asked.text(address))
        return true
    }

    static func received(_ task: AgentContactTask, dataRoot: URL) {
        do { try Asked.at(dataRoot).changePickup(key: AgentContactTask.key(id: task.id, owner: task.owner)) }
        catch { nativeLog("Contact answer %@ may be offered again: %@", task.id, error.localizedDescription) }
    }

    private static func messages(_ items: [AgentConversationStore.Held], conversation: String) -> [[String: String]] {
        items.map {
            var message = ["at": NativeTimestampFormat.plainZulu($0.at), "text": $0.text, "conversation_id": $0.conversation ?? conversation,
                "conversation_name": $0.name]
            message["reply_to"] = $0.replyTo
            return message
        }
    }

    func adding(to object: [String: Any]) -> [String: Any] {
        guard !mcp.messages.isEmpty || mcp.remaining > 0 else { return object }
        var result = object
        result["held_messages"] = mcp.messages
        result["held_remaining"] = mcp.remaining
        return result
    }

    var metadata: JSONValue {
        guard !mcp.messages.isEmpty || mcp.remaining > 0 else { return .object([:]) }
        return JSONValue(fromFoundation: ["nativeagent.held_messages": mcp.messages, "nativeagent.held_remaining": mcp.remaining])
    }

    static func failure(_ error: Error, dataRoot: URL) -> [String: Any] {
        ["error": "held_message_drain_failed", "source": AgentConversationStore(dataRoot: dataRoot).fileURL.path,
            "detail": NativeAgentSecretRedactor.redactText(error.localizedDescription)]
    }
}
