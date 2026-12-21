// Blueprint: | `NativeAgentEngine+DiagnosticsLivingStatus.swift` | Refresh diagnostics from published Desk revisions, cognition and file changes |

extension NativeAgentEngine {
    public func refreshDiagnosticsLivingStatus() async {
        await cognitionView.livingStatus.refresh(view: cognitionView, desk: desk)
    }

    func observeDiagnosticsLivingStatus() async {
        async let files: Void = LivingStatusFileWatch.observe(dataRoot: dataRoot, availabilityDidChange: { [self] in
            await cognitionView.livingStatus.watchAvailability($0)
        }, refresh: { [self] in await refreshDiagnosticsLivingStatus() })
        async let board: Void = EngineFaceProjection.watch(read: { [desk] in (desk.page.id, desk.liveUpdateError) }) { [self] _ in
            await cognitionView.livingStatus.refresh(view: cognitionView, desk: desk, deskOnly: true)
        }
        async let faces: Void = observeLivingStatusFace()
        let changes = await cognitionView.changes()
        await refreshDiagnosticsLivingStatus()
        await pages.refresh(page: "diagnostics")
        for await _ in changes {
            guard !Task.isCancelled else { return }
            await refreshDiagnosticsLivingStatus()
        }
        await files
        await board
        await faces
    }

    private func observeLivingStatusFace() async {
        for await _ in await cognitionView.livingStatus.changes() {
            guard !Task.isCancelled else { return }
            await pages.refresh(page: "diagnostics")
        }
    }
}
