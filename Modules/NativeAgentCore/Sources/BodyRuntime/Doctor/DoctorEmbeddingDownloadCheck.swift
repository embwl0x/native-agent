import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoctorEmbeddingDownloadCheck.swift` | `DoctorEmbeddingDownloadCheck` enum; embedding download health `read`, `repair` |

@MainActor
public enum DoctorEmbeddingDownloadCheck {
    public static let id = "live.embedding_download"
    public static let title = "Memory model download"

    public static func read(dataRoot: URL = PersistenceCore.defaultDataRoot()) async -> (check: CheckResult, epochMismatch: Bool, resumableTransfer: Bool) {
        guard let runtime = await MemoryStore.shared.embeddingRuntimeSnapshot() else {
            return (CheckResult.unread(source: "extras/coreml and extras/.coreml-download", id: id, title: title,
                               detail: "The embedding runtime is unavailable, so the need for a model download cannot be checked.",
                               recovery: "Restart NativeAgent, then run Doctor again to check the memory model download."), false, false)
        }
        guard runtime.requestedBackend != ManagedEmbeddingProvider.mockBackend else {
            return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "not needed",
                               detail: "A separate memory model download is not required by the current embedding mode."), false, false)
        }
        guard let url = Bundle.main.url(forResource: "embedding-download", withExtension: "json") else {
            return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "not needed",
                               detail: "No separate download is configured; the bundled model is checked by Core ML Embedder."), false, false)
        }
        let descriptor: EmbeddingModelDownload.Descriptor
        do {
            guard let configured = try EmbeddingModelDownload.configuredDescriptor(at: url) else {
                throw EmbeddingModelDownload.Failure.invalidRelease
            }
            descriptor = configured
        } catch {
            return (CheckResult(source: "NativeAgent.app/Contents/Resources/embedding-download.json", id: id, title: title, status: "fail",
                               detail: error.localizedDescription,
                               harm: "The required memory model cannot be downloaded.",
                               human_action: """
                                   Tell the user: this copy of NativeAgent has an unreadable or invalid embedding-download.json; preserve the reported \
                                   descriptor error.
                                   """, owner: .builder), false, false)
        }
        guard descriptor.distribution == "separate-download" else {
            return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "not needed",
                               detail: "The model is bundled; no separate transfer is required."), false, false)
        }
        let target = dataRoot.appendingPathComponent("extras/coreml")
        let download = await EmbeddingModelDownloadController.shared.doctorSnapshot()
        let installation: EmbeddingModelDownload.Installation
        do { installation = try EmbeddingModelDownload.inspectInstallation(at: target) }
        catch {
            return (CheckResult.unread(source: target.path, id: id, title: title,
                               detail: "Installation could not be inspected: \(error.localizedDescription)"), false, false)
        }
        if case .unknown(let reason) = installation.ownership {
            return (CheckResult.unread(source: target.path, id: id, title: title,
                               detail: """
                                   Installation is unverified: ownership is unknown; bytes are preserved. \(reason) \
                                   \(installation.modelFailure ?? "The manifest and model artifacts passed inspection; Core ML Embedder checks loading.")
                                   """,
                               recovery: EmbeddingModelDownload.ownershipRepairInstruction(at: target)), false, false)
        }
        if case .downloader(let installedRelease) = installation.ownership, installedRelease == descriptor.sha256 {
            if let failure = installation.modelFailure {
                return (CheckResult(source: target.path, id: id, title: title, status: "fail",
                                   detail: "Downloader ownership is checked, but the model is unusable: \(failure)",
                                   human_action: "Choose Check / resume on the Memory model download row to repair this installation."), false, false)
            }
            do {
                let state = try await MemoryStore.shared.memoryEmbeddingEpochState()
                guard let epoch = try await MemoryStore.shared.embeddingEpoch() else {
                    return (CheckResult.unread(source: "extras/coreml and memory/memory.sqlite: embedding epoch", id: id, title: title,
                                       detail: "The installed memory model's embedding epoch is unavailable."), false, false)
                }
                if state.activeEpoch != epoch.rawValue || state.dimensions != runtime.dimensions {
                    return (CheckResult(source: "extras/coreml and memory/memory.sqlite: embedding epoch", id: id, title: title, status: "warn",
                                       detail: "The installed memory model and memory search have different embedding epochs.",
                                       harm: "The agent cannot reliably find memories using the installed model.",
                                       human_action: "Press Repair in Diagnostics → Checks to retry memory search reconciliation.",
                                           repair_available: true), true, false)
                }
            } catch {
                return (CheckResult.unread(source: "extras/coreml and memory/memory.sqlite: embedding epoch", id: id, title: title,
                                   detail: "The installed memory model's memory search epoch could not be checked: \(error.localizedDescription)"), false,
                                       false)
            }
            if let failure = download.cleanupFailure {
                return (CheckResult(source: "extras/.coreml-download", id: id, title: title, status: "warn",
                                   detail: """
                                       The model target was installed and memory search uses its epoch; staging cleanup failed independently: \(failure).
                                       """), false, false)
            }
            return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "ok",
                               detail: "An installed model is present and memory search uses its embedding epoch; Core ML Embedder checks loadability."), false,
                                   false)
        }
        let phase = download.phase
        if download.running {
            return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "unmeasured",
                               detail: "The memory model transfer is running: \(phase)."), false, false)
        }
        return await inspectTransfer(dataRoot: dataRoot, descriptor: descriptor, phase: phase)
    }

    private static func inspectTransfer(dataRoot: URL, descriptor: EmbeddingModelDownload.Descriptor, phase: String) async
        -> (check: CheckResult, epochMismatch: Bool, resumableTransfer: Bool) {
        let work = dataRoot.appendingPathComponent("extras/.coreml-download/\(descriptor.sha256)")
        if FileManager.default.fileExists(atPath: work.appendingPathComponent("invalid-parts").path) {
            return (CheckResult(source: "extras/.coreml-download/\(descriptor.sha256)",
                               id: id, title: title, status: "fail",
                               detail: "The saved memory model parts failed the release digest check and were preserved.",
                               harm: "The required memory model cannot be installed from these saved parts.",
                               human_action: ToolFailureError.fileRepairInstruction(work,
                                   shape:
                                   "These downloaded memory model parts failed the release digest and the download refuses them while they sit here. "
                                   + """
                                       Move this whole directory intact to a sibling recovery name, never deleting a part, so app embeddings.resume downloads \
                                       the release model again.
                                       """)), false, false)
        }
        let userPause: EmbeddingModelDownload.UserPause
        do { userPause = try await EmbeddingModelDownloadController.shared.doctorUserPause() }
        catch {
            return (CheckResult.unread(source: "extras/.coreml-download", id: id, title: title,
                               detail: "Download pause state could not be read: \(error.localizedDescription)"), false, false)
        }
        if userPause == .paused {
            return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "off",
                               detail: "The memory model transfer was paused by the user."), false, false)
        }
        let ranges = EmbeddingModelDownload.ranges(size: descriptor.byteLength)
        var bytes: Int64 = 0
        for (index, range) in ranges.enumerated() {
            let part = work.appendingPathComponent("part-\(index)")
            do {
                let size = try EmbeddingModelDownload.partByteLength(at: part)
                guard size <= range.count else { throw EmbeddingModelDownload.Failure.invalidRange }
                bytes += size
            } catch {
                return (CheckResult(source: part.path, id: id, title: title, status: "fail",
                                   detail: "Saved part cannot be resumed: \(error.localizedDescription)",
                                   harm: "The required memory model cannot be installed until this part is repaired."), false, false)
            }
        }
        if bytes > 0, bytes < descriptor.byteLength {
            return (CheckResult(source: "extras/.coreml-download/\(descriptor.sha256)", id: id, title: title, status: "warn",
                               detail: """
                                   A resumable memory model transfer has \(bytes) of \(descriptor.byteLength) bytes saved; the owner will verify the final \
                                   digest before installation.
                                   """,
                               harm: "Memory search cannot use the required model until its transfer finishes.",
                               human_action: "Press Repair in Diagnostics → Checks to resume the saved transfer.",
                               repair_available: true), false, true)
        }
        if bytes == descriptor.byteLength {
            return (CheckResult(source: "extras/.coreml-download/\(descriptor.sha256)",
                               nextCall: ToolFailureError.call("app", ["action": .string("embeddings.resume"), "args": .object([:])]),
                               id: id, title: title, status: "warn",
                               detail: "The memory model archive is fully downloaded but has not been installed; current phase: \(phase).",
                               harm: "Memory search cannot use the required model until it is installed.",
                               human_action: "Open Diagnostics and choose Check / resume on the Memory model download row to verify and install it."), false,
                                   false)
        }
        return (CheckResult(source: "extras/coreml and extras/.coreml-download", id: id, title: title, status: "warn",
                           detail: "The required separate memory model has not been downloaded; current phase: \(phase).",
                           human_action: "Open Diagnostics and choose Check / resume on the Memory model download row."), false, false)
    }

    public static func repair(dataRoot: URL = PersistenceCore.defaultDataRoot(), scope: DoctorRepairScope) async -> DoctorExecutableRepair? {
        let before = await read(dataRoot: dataRoot)
        guard before.epochMismatch ? scope == .button : before.resumableTransfer else { return nil }
        return DoctorExecutableRepair(checkID: id) {
            let current = await read(dataRoot: dataRoot)
            guard before.epochMismatch ? current.epochMismatch : current.resumableTransfer else {
                return .unverified(before.epochMismatch
                    ? "Repair skipped: the memory search epoch changed."
                    : "Repair skipped: the transfer state changed.")
            }
            if before.epochMismatch {
                return await MemoryStore.shared.reconcileEmbeddingEpochAtLaunch()
                    ? .completed("Completed: memory search now uses the installed model's embedding epoch.")
                    : .unverified("Memory search reconciliation did not complete; the prior corpus was retained.")
            }
            let completed = await EmbeddingModelDownloadController.shared.resumeForDoctor()
            return completed
                ? .completed("Completed: resumed the verified-range transfer and reconciled memory search.")
                : .unverified("Resume did not complete; the download owner retained its saved parts and reported the current phase.")
        }
    }
}
