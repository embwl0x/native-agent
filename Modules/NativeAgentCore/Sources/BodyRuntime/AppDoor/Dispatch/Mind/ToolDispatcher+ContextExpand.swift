import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+ContextExpand.swift` | Execute a checked context expansion route |

struct ContextExpansion: DoorAnswer {
    let text: String
    let atomId: String
    let sourceId: String
    let offset: Int
    let nextOffset: Int?
    let fullCharacterCount: Int
    let truncated: Bool
    let generationId: Int64
    let receiptId: String
}

extension ToolDispatcher {
    func impl_context_expand(turn: Turn, invocation: ChatToolInvocation, input: ContextExpandArgs) async throws -> JSONValue {
        let locator = ContextExpandRoute.normalizeLocator(input.atomID)
        if input.page != nil {
            throw ToolFailureError("page applies only to result: handles, not offered atoms, history: or body:.",
                argumentPath: "page", effects: .none, code: "bad_input", status: .refused,
                instruction: "Use offset and max_characters (following next_offset) for atoms and history:, or omit page for body:.",
                recovery: .correctArguments)
        }
        if locator.hasPrefix("body:") {
            return await TurnBodyAccess.read(invocation.bodyField, root: dataRoot, turn: turn, session: turn.verifiedSessionID ?? turn.session,
                                             joint: String(locator.dropFirst(5)))
        }
        if locator.hasPrefix("history:") {
            let offset = try input.offset.map { value in
                guard let offset = value.wire.exactIntegerValue else { throw ContextExpansionError.invalidCharacterOffset }
                return offset
            } ?? 0
            guard offset >= 0 else { throw ContextExpansionError.invalidCharacterOffset }
            let maximum = max(1, min(input.maxCharacters ?? 8_000, 12_000))
            guard let place = HistoryPlace(reference: locator, session: nil) else {
                throw ToolFailureError("A history pointer needs a message id.", argumentPath: "atom_id", effects: .none)
            }
            let message = ReadChatMessageArgs(place: place, offset: offset, limit: maximum)
            let result = try await impl_read_chat_message(input: message, turn: turn)
            guard case .object(var fields) = result else { return result }
            fields["atom_id"] = .string(locator)
            if fields["next_offset"] == nil { fields["next_offset"] = .null }
            return .object(fields)
        }
        guard let prepared = invocation.preparedContext else {
            return .object([
                "status": .string("failed"),
                "reason": .string("context_generation_unavailable"),
                "message": .string("I have no context pointers this turn. Read the source with memory.recall, files.read or the original action."),
            ])
        }
        let offered = prepared.packet.expandablePointers
        var given = locator.split(separator: " ").first.map(String.init)
        if given?.isEmpty != false, offered.count == 1 { given = offered[0].atomID.rawValue }
        guard let id = given, let pointer = offered.first(where: { $0.atomID.rawValue == id }) else {
            var failure: [String: JSONValue] = [
                "status": .string("failed"),
                "effects": .string("none"),
                "reason": .string(given == nil ? "missing_atom_id" : "pointer_not_offered_this_turn"),
                "message": .string(offered.isEmpty ? "I have no context pointers this turn. Read the source directly."
                    : "I can only expand atoms offered this turn. Choose atom_id from offered_atom_ids."),
                "offered_atom_ids": .array(offered.map { .string($0.atomID.rawValue) }),
            ]
            failure["atom_id"] = given.map(JSONValue.string)
            return .object(failure)
        }
        let atomID = pointer.atomID
        let requestedMaximum = input.maxCharacters
        let offset = try input.offset.map { value in
            guard let offset = value.wire.exactIntegerValue else { throw ContextExpansionError.invalidCharacterOffset }
            return offset
        } ?? 0
        let withheld = await prepared.verify(pointer)
        if !withheld.atomIDs.isEmpty {
            let why = withheld.unverified.map(\.reason).joined(separator: "; ")
            return .object([
                "status": .string("failed"),
                "reason": .string("context_atom_withheld"),
                "message": .string(why.isEmpty
                    ? "This item is no longer available to this turn: its owner retired or narrowed it since the turn began."
                    : why),
            ])
        }
        if prepared.packet.associationPointers.contains(pointer) {
            let session = turn.verifiedSessionID ?? turn.session
            let surface = ContextSurface(rawValue: turn.envelope?.surface ?? prepared.need.surface.rawValue)
            guard session == prepared.need.sessionID, surface == prepared.need.surface,
                  let audience = AssociationAudience(turn: turn, session: session, surface: surface, origin: prepared.need.origin),
                  let atom = prepared.generation.atoms(id: atomID).first, audience.permits(atom.draft) else {
                return .object(["status": .string("failed"), "reason": .string("association_audience_withheld")])
            }
        }
        let result = try ContextExpander().expand(
            pointer,
            for: prepared.need,
            from: prepared.generation,
            pinnedTo: prepared.lease.snapshot,
            maximumCharacters: requestedMaximum,
            offset: offset,
            offeredSelectedItems: prepared.packet.selectedItems.filter { item in
                offered.contains(item.pointer)
            }, offeredPacket: prepared.packet
        )
        await prepared.openedPage(result)
        let expanded = ContextExpansion(text: result.text, atomId: result.receipt.atomID.rawValue, sourceId: result.receipt.sourceID.rawValue,
            offset: result.receipt.characterOffset, nextOffset: result.nextOffset, fullCharacterCount: result.receipt.fullCharacterCount,
            truncated: result.truncated, generationId: result.receipt.generationID, receiptId: result.receipt.id)
        let sources = prepared.generation.atoms(id: pointer.atomID).flatMap { ContextMemoryLead.untrustedSources(for: $0.draft) }
        let steering = MemoryDataProvenance.steering(sources, dataRoot: turn.dataRoot)
        return try expanded.answer(status: "ok", MemoryDataProvenance.fields(steeredBy: steering))
    }
}
