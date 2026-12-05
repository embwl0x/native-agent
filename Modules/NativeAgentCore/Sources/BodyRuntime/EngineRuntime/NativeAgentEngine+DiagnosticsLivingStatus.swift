import SenseCore
// Blueprint: | `NativeAgentEngine+DiagnosticsLivingStatus.swift` | Attach diagnostics and face observations to living status |

extension NativeAgentEngine {
    public func refreshDiagnosticsLivingStatus() async {
        await cognitionView.livingStatus.refresh(view: cognitionView, desk: desk)
    }

    func observeDiagnosticsLivingStatus() async {
        async let files: Void = LivingStatusFileWatch.observe(dataRoot: dataRoot, availabilityDidChange: { [self] in
            await cognitionView.livingStatus.watchAvailability($0)
        }, refresh: { [self] in await refreshDiagnosticsLivingStatus() })
        async let matters: Void = observeLivingStatusMatters()
        async let faces: Void = observeLivingStatusFace()
        let changes = await cognitionView.changes()
        // Subscribe before the first read; process-local changes remain buffered while the read suspends.
        await refreshDiagnosticsLivingStatus()
        await pages.refresh(page: "diagnostics")
        for await _ in changes {
            guard !Task.isCancelled else { return }
            await refreshDiagnosticsLivingStatus()
        }
        await files
        await matters
        await faces
    }

    private func observeLivingStatusFace() async {
        for await _ in await cognitionView.livingStatus.changes() {
            guard !Task.isCancelled else { return }
            await pages.refresh(page: "diagnostics")
        }
    }

    private func observeLivingStatusMatters() async {
        for await _ in await ForPerson.at(dataRoot).changes() {
            guard !Task.isCancelled else { return }
            await refreshDiagnosticsLivingStatus()
        }
    }
}
