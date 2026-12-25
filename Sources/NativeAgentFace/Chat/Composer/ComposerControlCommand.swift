import Foundation
import NativeAgentShared
// Blueprint: | `ComposerControlCommand.swift` | Checked native composer requests retain their conversation and real body result |

struct ComposerControlCommand: Identifiable {
    struct Issue: Identifiable {
        let id: UUID
        let message: String
    }

    enum Operation {
        case trust(MobileTrustAction.Preset, confirmed: Bool)
        case handBack(UInt64)

        var words: String {
            switch self {
            case .trust: "change Trust"
            case .handBack: "hand back Mac control"
            }
        }
    }

    let id = UUID()
    let session: String
    let operation: Operation

    @MainActor func perform(_ appModel: AppModel) async throws {
        try Task.checkCancellation()
        switch operation {
        case .trust(let preset, let confirmed):
            let read = PageActRequest(page: "trust", row: "policy", action: "read_revision",
                                      value: nil, expectedRevision: nil, expectedCall: nil)
            guard case .result(.string(let revision)) = try await appModel.checkedFaceAct(.pageAct(read)) else {
                throw appModel.chatProtocolFailure("the current Trust revision.")
            }
            try Task.checkCancellation()
            let request = TrustPresetRequest(preset: preset.rawValue, confirmed: confirmed, expectedRevision: revision)
            guard case .trust = try await appModel.checkedFaceAct(.applyTrustPreset(request)) else {
                throw appModel.chatProtocolFailure("the saved Trust settings.")
            }
        case .handBack(let generation):
            try await appModel.client.act(.handBackMacControl(expectedGeneration: generation)).checkedAcknowledgement()
        }
    }
}
