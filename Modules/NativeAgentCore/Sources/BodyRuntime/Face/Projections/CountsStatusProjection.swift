import DeskCore
import MacNerves
import Foundation
import MindCore
import NativeAgentShared
import Observation
import PersistenceCore
// Blueprint: | `CountsStatusProjection.swift` | `CountsStatusProjection`: ordered off-main health, capture, download and toast values, plus phone page invalidation |

public actor CountsStatusProjection {
    struct Input: Sendable {
        let health: RuntimeHealth?
        let capturePolicy: ActivityPolicy
        let captureAvailability: ActivityWatchController.PolicyAvailability
        let isCapturing: Bool
    }

    private enum Change: Sendable {
        case owners(Input)
        case download(EmbeddingDownloadStatus, Bool)
        case toasts(UUID, [SystemToast])
        case removeToastCenter(UUID)
    }

    private let countsFeed: CountsFeedProjection
    private var value = CountStatusValues()
    private var sent: CountStatusValues?
    private var phoneFaceObservation: Task<Void, Never>?
    private var ownerObservation: Task<Void, Never>?
    private var downloadObservation: Task<Void, Never>?
    private var toastObservations: [UUID: Task<Void, Never>] = [:]
    private nonisolated let changes: AsyncStream<Change>.Continuation

    public init(countsFeed: CountsFeedProjection) {
        self.countsFeed = countsFeed
        let (stream, continuation) = AsyncStream.makeStream(of: Change.self)
        changes = continuation
        Task { [weak self] in
            for await change in stream {
                guard let self else { return }
                await self.apply(change)
            }
        }
    }

    deinit {
        phoneFaceObservation?.cancel()
        ownerObservation?.cancel()
        downloadObservation?.cancel()
        for task in toastObservations.values { task.cancel() }
        changes.finish()
    }

    func observePhoneFace(_ sync: SyncFacade) {
        phoneFaceObservation?.cancel()
        phoneFaceObservation = Task { @MainActor in
            await sync.loadSecret()
            let changes = Observations {
                _ = sync.phoneFaceState
            }
            for await _ in changes {
                guard !Task.isCancelled else { return }
                NotificationCenter.default.post(ConnectorFaceChange.PhoneDidChange())
            }
        }
    }

    func observeOwners(_ inputs: Observations<Input, Never>) {
        ownerObservation?.cancel()
        ownerObservation = Task { [changes] in
            for await input in inputs {
                guard !Task.isCancelled else { return }
                changes.yield(.owners(input))
            }
        }
    }

    nonisolated func submitDownload(_ status: EmbeddingDownloadStatus, activating: Bool) {
        changes.yield(.download(status, activating))
    }

    func observeDownload(_ updates: AsyncStream<EmbeddingModelDownloadController.Update>) {
        downloadObservation?.cancel()
        downloadObservation = Task { [weak self] in
            for await update in updates {
                guard !Task.isCancelled, let self else { return }
                submitDownload(update.status, activating: update.activating)
            }
        }
    }

    public func observeToasts(_ center: SystemToastCenter) {
        let id = center.id
        guard toastObservations[id] == nil else { return }
        toastObservations[id] = Task { [weak self, weak center] in
            guard let updates = await center?.updates() else {
                await self?.retireToasts(id)
                return
            }
            for await queue in updates {
                guard !Task.isCancelled, let self else { return }
                changes.yield(.toasts(id, queue))
            }
            await self?.retireToasts(id)
        }
    }

    private func retireToasts(_ id: UUID) {
        toastObservations.removeValue(forKey: id)
        changes.yield(.removeToastCenter(id))
    }

    private func apply(_ change: Change) async {
        switch change {
        case .owners(let input):
            value.health = input.health
            let availability: ActivityCaptureFace.Availability
            switch input.captureAvailability {
            case .loading: availability = .reading
            case .available: availability = .available
            case .unavailable(let issue): availability = .unavailable(NativeAppSecretRedactor.redactText(issue))
            }
            value.capture = .init(isCapturing: input.isCapturing,
                capturesTitles: input.capturePolicy.captureTitles && !input.capturePolicy.appNameOnlyMode, availability: availability)
        case .download(let status, let activating):
            var disclosed = status
            disclosed.phase = NativeAppSecretRedactor.redactText(status.phase)
            disclosed.cleanupFailure = status.cleanupFailure.map(NativeAppSecretRedactor.redactText)
            value.download = .init(status: disclosed, activating: activating)
        case .toasts(let center, let queue):
            value.toastQueues[center] = queue.map {
                SystemToast(kind: $0.kind, text: NativeAppSecretRedactor.redactText($0.text),
                    autoDismissAfter: $0.autoDismissAfter, id: $0.id, createdAt: $0.createdAt)
            }
        case .removeToastCenter(let center):
            value.toastQueues.removeValue(forKey: center)
        }
        guard value != sent else { return }
        sent = value
        await countsFeed.updateStatuses(value)
    }
}

extension SyncFacade {
    var phoneFaceState: (connection: NAPhoneConnection?, status: String, standing: NAPhoneStanding?, pairingError: String?,
                         phonePairedElsewhere: Bool, isCheckingPairing: Bool, phones: [PairedPhoneAuthority.Phone], message: String?) {
        (connection, status, standing, pairingError, phonePairedElsewhere, isCheckingPairing, phones, message)
    }
}

extension NativeAgentEngine {
    @MainActor public func bindCountStatusSources() {
        let updates = EmbeddingModelDownloadController.shared.updates()
        let inputs = Observations { [doctor, activityWatch] in
            CountsStatusProjection.Input(health: doctor.health, capturePolicy: activityWatch.policy,
                captureAvailability: activityWatch.policyAvailability, isCapturing: activityWatch.isCapturing)
        }
        Task { [countsStatus] in
            await countsStatus.observeDownload(updates)
            await countsStatus.observeOwners(inputs)
        }
    }
}
