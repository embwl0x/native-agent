import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `OnboardingRecovery.swift` | Recovery uses the durable disposition returned by an act, never the drawing feed |

extension OnboardingWizardState {
    func present(_ reading: OnboardingReadback) {
        readFailed = false
        errorMessage = reading.detail
        pendingRecoveryNeedsReset = false
        switch reading.disposition {
        case .resume: step = .resume
        case .repairProfile:
            if !profileRepairOnly { prepareProfileRepair() }
            profileRepairOnly = true
            step = .profileRepair
        case .profileUnreadable: step = .error
        case .reset, .blockedNeedsReset:
            errorMessage = "I found a saved personality but no record of setup finishing. Starting over sets that personality aside in its history."
            pendingRecoveryNeedsReset = true
            step = .error
        case .alreadyOnboarded: step = .done
        case .fresh:
            profileRepairOnly = false
            step = .page
        }
    }

    func failed(_ error: any Error, reading: Bool = false) {
        readFailed = reading
        pendingRecoveryNeedsReset = (error as? WireFailure)?.code == "onboarding_conflict"
        errorMessage = error.localizedDescription
        step = .error
    }
}

extension OnboardingWizard {
    func loadOnboardingState() async {
        do {
            let reading = try await appModel.readOnboarding()
            guard reading.disposition.requiresPresentation else { onComplete(); return }
            state.present(reading)
        } catch { state.failed(error, reading: true) }
    }

    func resumeSetup() async {
        do {
            try await appModel.resumePendingOnboarding()
            finishSuccessfulOnboarding()
        } catch { state.failed(error) }
    }

    func resetPendingOnboarding() async {
        do {
            _ = try await appModel.resetOnboarding(confirm: true).requiredObject()
            state.releaseNames(agent: state.suggestedName, user: OnboardingWizardState.accountName)
            await loadOnboardingState()
        } catch { state.failed(error) }
    }
}

struct ErrorStep: View {
    let state: OnboardingWizardState
    let onRetry: () async -> Void
    let onReset: (() async -> Void)?
    var body: some View {
        let actions: [PartFace.Action] = [.init(id: "read", label: "Try again", call: .init("onboarding.recover"))]
            + (onReset == nil ? [] : [.init(id: "reset", label: "Start setup over", role: .destructive, call: .init("onboarding.reset"))])
        FaceView(face: PartFace(sections: [
            .init(id: "onboarding.error", rows: [.init(id: "onboarding.error",
                title: state.readFailed ? "I can't read setup yet." : "I couldn't finish setup on this Mac.", detail: state.errorMessage, tone: .failed, actions: actions)])
        ]), door: ClosureFaceDoor(open: { _ in }) { input in
            if input.action == "reset" { await onReset?() } else { await onRetry() }
            return .init(effects: .none, accepted: true)
        }, session: state.forms)
    }
}
