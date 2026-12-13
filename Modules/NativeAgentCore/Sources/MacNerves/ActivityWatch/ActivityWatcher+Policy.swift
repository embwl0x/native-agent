import Foundation
import AppKit
import ApplicationServices
import NativeAgentCore
// Blueprint: | `ActivityWatcher+Policy.swift` | Capture policy and purge ordering; external policy may tighten only; deletion follows older writes |

extension ActivityWatcher {
    public func updatePolicy(_ policy: ActivityPolicy) {
        let (wasEnabled, installed, generation, stopPending, announceStopping) = withLock {
            let wasEnabled = _captureEnabled && _policyAvailable
            _policyAvailable = true
            _captureEnabled = policy.captureEnabled
            _lastKnownPolicy = policy
            let installed = _installed
            let generation = _generation
            var announceStopping = false
            if policy.captureEnabled {
                if _stopping || _stopRequested { _restartAfterStop = true }
            } else {
                _stopRequested = installed
                _restartAfterStop = false
                if installed, _lifecycleState != .stopping {
                    _lifecycleState = .stopping
                    announceStopping = true
                }
            }
            let stopPending = _stopping || _stopRequested
            return (wasEnabled, installed, generation, stopPending, announceStopping)
        }
        if announceStopping { lifecycleChanged?(.stopping) }

        switch (wasEnabled || installed, policy.captureEnabled) {
        case (_, false):
            if installed {
                enqueuePolicy()
                Task { [weak self] in await self?.stopForPolicyDisable(generation: generation) }
            }
        case (false, true):
            if stopPending {
                enqueuePolicy()
            } else {
                Task { [weak self] in _ = await self?.startBounded() }
            }
        case (true, true):
            if installed {
                enqueuePolicy()
            } else {
                Task { [weak self] in _ = await self?.startBounded() }
            }
        }
    }

    public func policyUnavailable() async {
        withLock { _policyAvailable = false }
        _ = await requestStop()
    }

    static func safelyPolled(
        _ polled: ActivityPolicy, current: ActivityPolicy, currentlyEnabled: Bool
    ) -> ActivityPolicy? {
        if polled.captureEnabled { guard currentlyEnabled, current.captureEnabled else { return nil } }

        var safe = polled
        safe.excludedBundleIDs = polled.excludedBundleIDs.union(current.excludedBundleIDs)
        safe.captureTitles = polled.captureTitles && current.captureTitles
        safe.browserTitlesEnabled = polled.browserTitlesEnabled && current.browserTitlesEnabled
        safe.allowModelAccess = polled.allowModelAccess && current.allowModelAccess
        safe.appNameOnlyMode = polled.appNameOnlyMode || current.appNameOnlyMode
        safe.retentionDays = min(polled.retentionDays, current.retentionDays)
        return safe
    }

    private func enqueuePolicy() {
        enqueueCapture { [weak self] in
            guard let self else { return }
            let policy = self.withLock { self._lastKnownPolicy }
            self.emit(self.engine.updatePolicy(policy, at: self.safeNow()))
        }
    }

    public func purgeExcluded(bundleID: String) async throws -> Int {
        try await withCheckedThrowingContinuation { completion in
            let handoff = enqueueCapture {
                let policy = self.withLock { self._lastKnownPolicy }
                self.emit(self.engine.updatePolicy(policy, at: self.safeNow()))
                self.continuation?.yield(.purge(bundleID: bundleID, completion: completion))
            }
            if handoff.accepted { return }

            Task {
                await handoff.drainingPump?.value
                do { completion.resume(returning: try await store.purge(bundleID: bundleID)) }
                catch { completion.resume(throwing: error) }
            }
        }
    }

    public func wipeAll() async throws -> Int {
        try await withCheckedThrowingContinuation { completion in
            let handoff = enqueueCapture {
                self.feed(.terminate(at: self.safeNow()))
                self.detachObserver()
                self.continuation?.yield(.wipe(completion: completion))
                self.seedFromFrontmostApplication()
            }
            if handoff.accepted { return }
            Task {
                await handoff.drainingPump?.value
                do { completion.resume(returning: try await store.wipeAll()) }
                catch { completion.resume(throwing: error) }
            }
        }
    }
}
