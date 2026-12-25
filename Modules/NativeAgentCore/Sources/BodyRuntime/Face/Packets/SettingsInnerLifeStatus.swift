import Foundation
// Blueprint: | `SettingsInnerLifeStatus.swift` | Settings inner-life runtime status and its provider, model or reapply remedy |

enum SettingsInnerLifeStatus {
    enum Recovery: Equatable {
        case configureProvider
        case selectModel
        case reapply
    }

    enum Tone: Equatable {
        case neutral
        case healthy
        case warning
        case unavailable
    }

    struct State: Equatable {
        let detail: String?
        let tone: Tone
        var recovery: Recovery? = nil
    }

    static func state(
        runtime: NativeSubconsciousRuntimeState?,
        reflectionRoute: NativeReflectionRouteStatus?
    ) -> State {
        guard let runtime else {
            return State(detail: "I can't read my inner life right now.", tone: .unavailable)
        }

        guard runtime.enabled else {
            let held = runtime.suspended.isEmpty ? nil
                : "Each part stays as you set it: " + runtime.suspended.joined(separator: ", ") + ". Turning this on resumes them."
            return State(detail: held, tone: .neutral, recovery: .reapply)
        }

        let inactiveLanes = inactiveLaneNames(runtime)
        let offAsSet = inactiveLanes.isEmpty ? nil : "Off as you set them: " + inactiveLanes.joined(separator: ", ") + "."
        guard runtime.reflectionEnabled, runtime.reflectionBudget > 0 else {
            return State(detail: lines("I'm running without reflection, as you set it.", offAsSet), tone: .healthy)
        }

        guard let reflectionRoute else {
            return State(detail: "I can't tell which model I reflect with right now.", tone: .unavailable)
        }

        guard reflectionRoute.isReady else {
            let detail = bounded(reflectionRoute.detail)
            let isUnavailable = detail.localizedCaseInsensitiveContains("unavailable")
                || detail.localizedCaseInsensitiveContains("failed")
            return State(
                detail: lines(reflectionRoute.providerReady
                    ? "The model I reflect with is no longer available. Choose another on Personality."
                    : isUnavailable ? "I can't reach the account I reflect with." : "I need a working provider account to reflect.", detail),
                tone: isUnavailable ? .unavailable : .warning,
                recovery: reflectionRoute.providerReady ? .selectModel : .configureProvider
            )
        }

        return State(detail: lines("I reflect with " + bounded(reflectionRoute.modelName ?? reflectionRoute.model) + ".", offAsSet), tone: .healthy)
    }

    private static func lines(_ first: String, _ second: String?) -> String {
        [first, second].compactMap { $0 }.joined(separator: "\n")
    }

    private static func inactiveLaneNames(_ runtime: NativeSubconsciousRuntimeState) -> [String] {
        var lanes: [String] = []
        if !runtime.capsuleEnabled { lanes.append("reply cues") }
        if !runtime.backgroundEnabled { lanes.append("background thinking") }
        if !runtime.reflectionEnabled { lanes.append("reflection") }
        if runtime.reflectionBudget <= 0 { lanes.append("daily reflection allowance") }
        if !runtime.organismEnabled { lanes.append("energy and body clock") }
        return lanes
    }

    private static func bounded(_ text: String) -> String {
        let normalized = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let fallback = normalized.isEmpty ? "No detail was supplied." : normalized
        let limit = 180
        return fallback.count > limit ? String(fallback.prefix(limit)) + "…" : fallback
    }
}
