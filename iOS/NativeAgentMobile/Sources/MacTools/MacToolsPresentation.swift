import Foundation
import NativeAgentShared
// Blueprint: | `MacToolsPresentation.swift` | Mac policy remedies, requested volume and off-main Spotlight result decoding |

enum MacToolsPolicyGatePresentation {
    enum State: Equatable {
        case snapshotUnavailable
        case macControlDisabled
        case iosRemoteDisabled
        case enabled
    }

    static func state(for policy: MacControlPolicyWireSnapshot?) -> State {
        guard let policy else { return .snapshotUnavailable }
        guard policy.enabled else { return .macControlDisabled }
        return policy.remoteFromIosAllowed ? .enabled : .iosRemoteDisabled
    }

    static func disabledDescription(for policy: MacControlPolicyWireSnapshot?) -> String {
        switch state(for: policy) {
        case .snapshotUnavailable:
            "No Mac Control policy snapshot yet. Keep the Mac app open until it publishes Trust settings."
        case .macControlDisabled:
            "Mac Control is disabled by policy. Enable Agent Access → Full Mac or turn on Mac Control in the Mac app's Trust tab."
        case .iosRemoteDisabled:
            "iOS remote control is disabled by policy. Enable iOS remote control in the Mac app's Trust tab under Mac Control."
        case .enabled:
            "Mac Tools are available."
        }
    }
}

enum MacToolsPrivilegePresentation {
    static func isAllowed(_ privilege: PhoneMacControlAction, policy: MacControlPolicyWireSnapshot?) -> Bool {
        guard let policy else { return false }
        return switch privilege {
        case .notification: policy.notificationsAllowed
        case .volume: policy.systemControlAllowed
        case .spotlight: policy.spotlightAllowed
        default: false
        }
    }

    static func disabledDescription(for privilege: PhoneMacControlAction) -> String {
        switch privilege {
        case .notification: "Notifications are disabled by Mac Control policy."
        case .volume: "System controls are disabled by Mac Control policy."
        case .spotlight: "Spotlight is disabled by Mac Control policy."
        default: "This action is unavailable in Mac Tools."
        }
    }
}

enum MacVolumeControlPresentation {
    static let currentVolumeDisclosure = "Pick a volume target to send to your Mac. This field doesn’t track later changes on the Mac."

    static func isValid(percent: Int) -> Bool {
        MacVolumeRequest.percentRange.contains(percent)
    }

    static func acknowledgement(percent: Int) -> String {
        "The Mac completed the request to set volume to \(percent)%."
    }
}

enum MacToolsSpotlightPresentation {
    enum Outcome: Equatable, Sendable {
        case noResults
        case results([String], partial: Bool)

        var rows: [String] {
            switch self {
            case .results(let results, _): results
            case .noResults: []
            }
        }

        var statusText: String {
            switch self {
            case .noResults:
                "I found no matches in the Mac’s home folder or Applications."
            case .results(let results, let partial):
                partial ? "I could only check part of the results (\(results.count) shown)." : "\(results.count) Spotlight \(results.count == 1 ? "result" : "results")."
            }
        }

    }

    @concurrent nonisolated static func outcome(from rawResponse: String) async throws -> Outcome {
        guard !rawResponse.isEmpty else {
            throw PartCallError(code: "spotlight_empty_response", message: "Mac returned an empty Spotlight response; results are unavailable.")
        }

        struct SearchResponse: Decodable {
            let results: [String]
            let partial: Bool?
        }
        let response = try JSONDecoder().decode(SearchResponse.self, from: Data(rawResponse.utf8))
        let partial = response.partial == true
        return response.results.isEmpty && !partial ? .noResults : .results(response.results, partial: partial)
    }
}
