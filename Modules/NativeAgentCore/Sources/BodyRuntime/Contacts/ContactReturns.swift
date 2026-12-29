import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactReturns.swift` | Returned contact news, published once: news already in the record is a yes. |

actor ContactReturns {
    static let shared = ContactReturns()

    func confirm(_ happening: Happening, dataRoot: URL) async throws -> Bool {
        try await ExperienceStore.at(dataRoot).experience(happening.id) != nil
    }

    private func routed(_ happening: Happening, dataRoot: URL, deliveryReceipt: Bool) throws -> Happening {
        var happening = happening
        let conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
        if conversations.isHelper(happening.route) { happening.route = nil }
        if happening.route == nil || WorkConversation.handle(happening.route) != nil || conversations.kind(happening.route) == .agent {
            happening.reply = nil
        }
        if deliveryReceipt {
            let kind = conversations.kind(happening.route)
            if kind == nil || kind == .agent { happening.route = nil }
            if happening.route == nil { happening.settled = true }
        }
        return happening
    }

    func post(_ happening: Happening, dataRoot: URL, deliveryReceipt: Bool = false) async -> Bool {
        do {
            if try await confirm(happening, dataRoot: dataRoot) { return true }
            try await Attention.postChecked(routed(happening, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt), dataRoot: dataRoot)
            return true
        } catch {
            if (try? await confirm(happening, dataRoot: dataRoot)) == true { return true }
            nativeLog("Contact return %@ is not published: %@", happening.once, error.localizedDescription)
            return false
        }
    }
}
