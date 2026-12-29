import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AppModel+Refresh.swift` | Checked refresh replies and user-request feedback |

enum FaceActionFeedback {
    static func message(_ error: any Error, action: String) -> String {
        "Couldn't \(action). \(error.localizedDescription)"
    }

    static func unexpected(_ expected: String) -> WireFailure {
        WireFailure(code: "unexpected_face_reply", message: "Not sure that went through. Check before trying again.",
                    cause: "The body did not return \(expected). The operation's outcome is unknown.", effects: .unknown)
    }
}

extension PartFace.Value {
    func requiredObject() throws -> [String: PartFace.Value] {
        guard case .object(let fields) = self else { throw FaceActionFeedback.unexpected("an object readback") }
        return fields
    }

}

@MainActor
extension AppModel {

    @discardableResult
    func requestFaceRefresh(_ scope: FaceRefreshScope, userInitiated: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        if !userInitiated { faceRefreshIssue = nil }
        do {
            try await client.act(.refresh(scope)).checkedAcknowledgement()
            return true
        } catch {
            guard !Task.isCancelled, userInitiated || !client.bodyLeft else { return false }
            setFailureStatus(error, action: "refresh the requested view")
            if userInitiated { systemToasts.push(error: statusText) }
            else { faceRefreshIssue = statusText }
            return false
        }
    }
}
