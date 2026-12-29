import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+Reset.swift` | Durable reset intent and recovery: the self leaves mind into its history, the window's last picture goes, then completion evidence is removed |
extension OnboardingClient {
    struct OnboardingResetTransactionManifest: Codable, Sendable {
        let schemaVersion: Int
        let transactionID: String
        let createdAt: String
        let dataRoot: String
        let completionManifestSHA256: String?
        let sentinelSHA256: String?
    }
    var resetTransactionManifestPath: URL {
        dataRoot.appendingPathComponent(NativeAgentPublicSafety.resetIntentPath)
    }
    @concurrent public func resetOnboarding(confirm: Bool) async throws -> OnboardingResetResult {
        if !confirm {
            return OnboardingResetResult(ok: false, error: "confirmation_required")
        }
        return try await DurableFiles.withFileLock(transactionManifestPath) {
            let manifest: OnboardingResetTransactionManifest
            if let pending = try Self.loadResetTransactionIfPresent(at: resetTransactionManifestPath, dataRoot: dataRoot) {
                manifest = pending
            } else {
                manifest = try await prepareResetTransactionLocked()
            }
            return try await commitPreparedResetTransaction(manifest)
        }
    }
    func reconcilePendingResetLocked() async throws {
        guard let pending = try Self.loadResetTransactionIfPresent(at: resetTransactionManifestPath, dataRoot: dataRoot) else { return }
        _ = try await commitPreparedResetTransaction(pending)
    }
    private func prepareResetTransactionLocked() async throws -> OnboardingResetTransactionManifest {
        let sentinel = dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionMarkerPath)
        let sentinelSHA256 = try await DurableFiles.withFileLock(sentinel) {
            try Self.fileHashIfPresent(sentinel, label: "the record that setup finished")
        }
        let completionManifestSHA256 = try Self.fileHashIfPresent(
            transactionManifestPath,
            label: "our unfinished setup"
        )
        let manifest = OnboardingResetTransactionManifest(
            schemaVersion: 1,
            transactionID: UUID().uuidString.lowercased(),
            createdAt: NativeTimestampFormat.fractionalZulu(Date()),
            dataRoot: Self.canonicalPath(dataRoot),
            completionManifestSHA256: completionManifestSHA256,
            sentinelSHA256: sentinelSHA256
        )
        try Self.writeTransaction(manifest, to: resetTransactionManifestPath, encodingContext: "the request to start over")
        return manifest
    }
    private func commitPreparedResetTransaction(
        _ manifest: OnboardingResetTransactionManifest
    ) async throws -> OnboardingResetResult {
        let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        try await storage.removeAllSelf(by: .user, reason: "reset")
        try WindowPicture.forgetPicture(dataRoot: dataRoot)
        try Self.ensureResetFileRemoved(
            expectedSHA256: manifest.completionManifestSHA256,
            at: transactionManifestPath,
            label: "our unfinished setup"
        )
        let sentinel = dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionMarkerPath)
        let expectedSentinelSHA256 = manifest.sentinelSHA256
        try await DurableFiles.withFileLock(sentinel) {
            try Self.ensureResetFileRemoved(
                expectedSHA256: expectedSentinelSHA256,
                at: sentinel,
                label: "the record that setup finished"
            )
        }
        do {
            try FileManager.default.removeItem(at: resetTransactionManifestPath)
            try DurableFiles.syncDirectory(resetTransactionManifestPath.deletingLastPathComponent())
        } catch {
            throw OnboardingError.ioFailure(
                "I couldn’t finish starting over. \(error.localizedDescription)"
            )
        }
        return OnboardingResetResult(ok: true)
    }
    static func loadResetTransactionIfPresent(
        at path: URL,
        dataRoot: URL
    ) throws -> OnboardingResetTransactionManifest? {
        guard let manifest = try readTransaction(OnboardingResetTransactionManifest.self, at: path,
                                                 label: "the request to start over") else { return nil }
        guard manifest.schemaVersion == 1,
              manifest.dataRoot == canonicalPath(dataRoot),
              !manifest.transactionID.isEmpty else {
            throw OnboardingError.ioFailure(
                "The request to start over belongs to a different folder or version of the app."
            )
        }
        for markerHash in [manifest.completionManifestSHA256, manifest.sentinelSHA256].compactMap({ $0 }) {
            guard markerHash.count == 64,
                  markerHash.unicodeScalars.allSatisfy({ scalar in
                      switch scalar.value {
                      case 0x30...0x39, 0x61...0x66: return true
                      default: return false
                      }
                  }) else {
                throw OnboardingError.ioFailure("I can’t verify the request to start over.")
            }
        }
        return manifest
    }
    static func fileHashIfPresent(_ path: URL, label: String) throws -> String? {
        guard try NativeAgentPublicSafety.onboardingEntryExists(at: path) else { return nil }
        do {
            return SHA256Hex.of(try Data(contentsOf: path))
        } catch {
            throw OnboardingError.ioFailure("I couldn’t read \(label) while starting over. \(error.localizedDescription)")
        }
    }
    static func ensureResetFileRemoved(
        expectedSHA256: String?,
        at path: URL,
        label: String
    ) throws {
        guard try NativeAgentPublicSafety.onboardingEntryExists(at: path) else {
            try DurableFiles.syncDirectory(path.deletingLastPathComponent())
            return
        }
        guard let expectedSHA256 else {
            throw OnboardingError.ioFailure("I found \(label) after we started over, so I left it in place.")
        }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            throw OnboardingError.ioFailure("I couldn’t read \(label), so I left it in place.")
        }
        guard SHA256Hex.of(data) == expectedSHA256 else {
            throw OnboardingError.ioFailure("I left \(label) in place because it changed while we were starting over.")
        }
        do {
            try FileManager.default.removeItem(at: path)
            try DurableFiles.syncDirectory(path.deletingLastPathComponent())
        } catch {
            throw OnboardingError.ioFailure(
                "I couldn’t remove \(label). \(error.localizedDescription)"
            )
        }
        guard try !NativeAgentPublicSafety.onboardingEntryExists(at: path) else {
            throw OnboardingError.ioFailure("I still see \(label) after trying to remove it.")
        }
    }
}
