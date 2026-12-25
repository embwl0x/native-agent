import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+Onboarding.swift` | Onboarding commands and durable disposition readback through the body |

struct OnboardingReadback {
    let disposition: OnboardingDisposition
    let detail: String?
}

@MainActor
extension AppModel {
    func readOnboarding() async throws -> OnboardingReadback {
        guard case .onboarding(let disposition, let detail) = try await checkedFaceAct(.onboarding(.start)) else {
            throw FaceActionFeedback.unexpected("the durable onboarding disposition")
        }
        return OnboardingReadback(disposition: disposition, detail: detail)
    }

    @discardableResult
    func completeOnboarding(agentName: String, personaType: String, userName: String) async throws -> PartFace.Value {
        try await performOnboarding(.complete(agentName: agentName, personaType: personaType, userName: userName))
    }

    @discardableResult
    func resumePendingOnboarding() async throws -> PartFace.Value {
        try await performOnboarding(.resume)
    }

    @discardableResult
    func repairOnboardingProfile(agentName: String, personaType: String, userName: String) async throws -> PartFace.Value {
        try await performOnboarding(.repairProfile(agentName: agentName, personaType: personaType, userName: userName))
    }

    @discardableResult
    func resetOnboarding(confirm: Bool = true) async throws -> PartFace.Value {
        try await performOnboarding(.reset(confirmed: confirm))
    }

    func bringAgent(copy: String) async throws { _ = try await performOnboarding(.bring(copy: copy)) }

    func leaveCopy() async throws { _ = try await performOnboarding(.leaveCopy) }

    private func performOnboarding(_ act: OnboardingAct) async throws -> PartFace.Value {
        let value = try await protectedFormAct(.onboarding(act)).checkedValue()
        let fields = try value.requiredObject()
        guard case .bool(let ok)? = fields["ok"] else { throw FaceActionFeedback.unexpected("the setup operation's outcome") }
        guard ok else {
            guard case .string(let code)? = fields["error"] else { throw FaceActionFeedback.unexpected("the setup failure's cause") }
            let detail: String?
            switch fields["detail"] {
            case .string(let text): detail = text
            case .null, nil: detail = nil
            default: throw FaceActionFeedback.unexpected("the setup failure's detail")
            }
            throw WireFailure(code: code, message: detail.flatMap { $0.isEmpty ? nil : $0 } ?? "Setup couldn't finish.",
                              cause: detail, effects: .unknown)
        }
        return value
    }
}
