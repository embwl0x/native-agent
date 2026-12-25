import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+PhonePairing.swift` | A phone's asking to pair and the user's answer: the card raised once in the conversation the user is in (its own filing carries the banner), and the one decision Connectors, Settings and the card share, which settles that card wherever it was answered |

extension DeviceSync {
    func askToPair(_ phone: PairedPhoneStore.Phone) async {
        do { try await owner.askToPair(phone) }
        catch { nativeLog("[pairing] the phone's asking was not raised in the chat; it stands in Connectors: %@", error.localizedDescription) }
    }
}

extension NativeAgentEngine {
    @MainActor func askToPair(_ phone: PairedPhoneStore.Phone) async throws {
        let shown = selectedConversationID
        guard let session = try shown.isEmpty ? ConversationAnchor.checkedCurrent(dataRoot: dataRoot)?.sessionId : shown else {
            throw PartCallError(code: "no_conversation", message: "No conversation is open to hold it.")
        }
        var card = InlineInteractionRegistry.connector("iphone",
            why: "My code for this iPhone is \(phone.code). \(NAPairingConfirmation.compare) Once paired it can chat with me and answer what I ask you.",
            dataRoot: dataRoot, declineConsequence: "until it is paired I am not on that iPhone.")
        card.title = "An iPhone wants to pair"
        card.options = [.init(id: phone.id, label: "Pair")]
        card.persistenceNote = "It stays paired until you remove it in Connectors."
        let origin = TurnEnvelope.native("pairing:" + phone.id)
        let turn = Turn(dataRoot: dataRoot, session: session).with(\.envelope, origin).with(\.verifiedSessionID, session)
        guard await interactions.raise(card, sessionID: session, resumable: false, origin: origin, turn: turn) != nil else {
            throw PartCallError(code: "card_not_filed", message: "The card could not be saved.")
        }
    }

    @MainActor public func removePhone(id: String) async -> Bool {
        guard let owner = sync.owner, await owner.pairedPhones.setStatus(.removed, id: id) else { return false }
        await interactions.phoneDecided(id, paired: false)
        return true
    }
}

extension InlineInteractionCoordinator {
    func phoneDecided(_ phone: String, paired: Bool) async {
        do {
            for open in try await platform.openInteractionCards() {
                guard let card = try await interaction(id: open.id, sessionID: open.sessionID), card.pairingPhone == phone, card.state.isOpen else { continue }
                if paired { await completeIfVerified(id: open.id, sessionID: open.sessionID) }
                else { _ = try await decline(id: open.id, sessionID: open.sessionID, resume: false, door: "mac", turn: nil) }
            }
        } catch { recordControlFailure(phone, error: error) }
    }

    static let movePhoneHere = NAPhoneStanding.elsewhere + " Choose Use my iPhone with this Mac in Connectors → iPhone."

    func pairPhone(_ phone: String) async throws {
        guard let owner = try engine.resolve().sync.owner else {
            throw PartCallError(code: "pairing_unavailable", message: "Pairing is unavailable on this Mac.")
        }
        guard !owner.bridge.phonePairedElsewhere else {
            throw PartCallError(code: "pairing_failed", message: Self.movePhoneHere)
        }
        guard await owner.pairedPhones.setStatus(.paired, id: phone) else {
            throw PartCallError(code: "pairing_failed", message: (owner.pairedPhones.message ?? "The pairing did not save.") + " The phone is as it was.")
        }
    }
}
