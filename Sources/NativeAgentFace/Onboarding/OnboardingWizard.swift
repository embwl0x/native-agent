import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `OnboardingWizard.swift` | First run in one sheet: the one setup page, then saving, recovery or a name repair |

struct OnboardingWizard: View {
    let state: OnboardingWizardState
    let onComplete: () -> Void

    var appModel: AppModel { state.appModel }
    @State private var scroll = ScrollPosition(edge: .top)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.lg) {
                header
                step
                    .motionArrival()
                    .id(state.step)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, NativeAgentSpacing.xl)
            .padding(.top, NativeAgentSpacing.pageTop)
            .padding(.bottom, NativeAgentSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($scroll)
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: state.step) { _, _ in scroll.scrollTo(edge: .top) }
        .shellSheetFrame(.setup)
        .houseSheet()
        .macFaceStyle()
    }

    private var header: some View {
        HStack(spacing: NativeAgentSpacing.md) {
            AgentMarkAlive(state: markState)
                .frame(width: NativeAgentShellLayout.avatarSize, height: NativeAgentShellLayout.avatarSize)
            Spacer(minLength: NativeAgentSpacing.md)
        }
    }

    private var markState: AgentActivity.Kind {
        switch state.step {
        case .resume, .building: .acting
        case .error: .trouble
        case .page, .done, .profileRepair: .rest
        }
    }

    @ViewBuilder private var step: some View {
        switch state.step {
        case .page:       OnboardingSetupPage(state: state) { await submitOnboarding() }
        case .resume:
            BuildingStep(state: state).task {
                let startup = Task { await resumeSetup() }
                state.startupTask = startup
                defer { state.startupTask = nil }
                await withTaskCancellationHandler { await startup.value } onCancel: { startup.cancel() }
            }
        case .building:   BuildingStep(state: state)
        case .done:       DoneStep(state: state, onComplete: onComplete)
        case .profileRepair:
            ProfileRepairStep(
                state: state,
                onSave: { await submitProfileRepair($0) },
                onRecheck: { await loadOnboardingState() }
            )
        case .error:      ErrorStep(state: state, onRetry: {
            await loadOnboardingState()
        }, onReset: state.pendingRecoveryNeedsReset ? {
            await resetPendingOnboarding()
        } : nil)
        }
    }

    private func submitOnboarding() async {
        guard state.step == .page, state.providerWait == nil else { return }
        state.step = .building
        do {
            try await appModel.completeOnboarding(
                agentName: state.trimmedAgentName,
                personaType: state.personaType,
                userName: state.trimmedUserName
            )
            finishSuccessfulOnboarding()
        } catch {
            state.failed(error)
        }
    }

    func finishSuccessfulOnboarding() {
        state.releaseNames(agent: state.agentName, user: state.userName)
        if state.profileRepairOnly { state.step = .done } else { onComplete() }
    }

}

private struct BuildingStep: View {
    let state: OnboardingWizardState
    var body: some View {
        FaceView(face: PartFace(sections: [
            .init(id: "onboarding.building", style: .waiting, rows: [.init(id: "building", title: "I’m saving your setup on this Mac…", tone: .live,
                actions: [.init(id: "cancel", label: "Cancel setup", call: .init("onboarding.cancel"))])])
        ]), door: ClosureFaceDoor(open: { _ in }) { _ in
            state.startupTask?.cancel()
            for operation in state.forms.operations.values where operation.item.row != "building" {
                state.forms.cancel(operation.item)
            }
            return .init(words: "Canceling setup…", effects: .none, accepted: true)
        }, session: state.forms)
    }
}
