import Foundation
import MindCore
import MacNerves
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+BodyContinuity.swift` | Restore and persist checked organism continuity |

extension NativeCognitionRuntime {
    private var bodyContinuity: Kept<OrganismPersistentState?> { Self.bodyContinuity(dataRoot) }

    static func bodyContinuity(_ dataRoot: URL) -> Kept<OrganismPersistentState?> {
        .at(dataRoot.appendingPathComponent("cognition/organism_state.json"), empty: nil, form: .json([.sortedKeys], iso8601: true))
    }

    func restoreOrganismContinuityIfAvailable() async {
        guard !organismContinuityRestored else { return }
        organismContinuityRestored = true
        defer { organismContinuityReadable = true }
        do {
            guard let state = try bodyContinuity.read() else { return }
            await organismKernel.restorePersistentState(state)
            organismRestoreFailedHard = false
            await substrate.recordReceipt(
                kind: "organism.restore",
                payload: .object([
                    "path": .string("cognition/organism_state.json"),
                    "schemaVersion": .int(Int64(state.schemaVersion)),
                    "signalCount": .int(Int64(state.signalCount)),
                ])
            )
        } catch {
            organismRestoreFailedHard = true
            await substrate.recordReceipt(
                kind: "organism.restore_failed",
                payload: .object([
                    "path": .string("cognition/organism_state.json"),
                    "error": .string(String(describing: error)),
                ])
            )
        }
    }

    @discardableResult
    func persistOrganismContinuity(reason: String) async -> Bool {
        await scheduleOrganismContinuityPersistence(reason: reason)?.value ?? false
    }

    @discardableResult
    func scheduleOrganismContinuityPersistence(reason: String) -> Task<Bool, Never>? {
        guard !organismRestoreFailedHard, organismContinuityReadable else { return nil }
        if let organismSaveWaiting { return organismSaveWaiting }
        let earlier = organismSave
        let save = Task {
            _ = await earlier?.value
            organismSaveWaiting = nil
            let saved = await saveOrganismContinuity(reason: reason)
            organismSaveFailed = !saved
            return saved
        }
        organismSaveWaiting = save
        organismSave = save
        return save
    }

    private func saveOrganismContinuity(reason: String) async -> Bool {
        let state = await organismKernel.exportContinuity(), kept = bodyContinuity
        do {
            try await Task.detached(priority: .utility) { try kept.edit(.startOver) { $0 = state } }.value
            return true
        } catch {
            await substrate.recordReceipt(
                kind: "organism.persist_failed",
                payload: .object([
                    "reason": .string(String(reason.prefix(120))),
                    "path": .string("cognition/organism_state.json"),
                    "error": .string(String(describing: error)),
                ])
            )
            return false
        }
    }
}
