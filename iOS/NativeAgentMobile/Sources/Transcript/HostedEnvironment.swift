import Observation
import SwiftUI
// Blueprint: | `HostedEnvironment.swift` | What a view hosted in the chat (the box; a picture, a card, a table) draws in: its surroundings handed over once, and again only when how things look has changed (text size, appearance, VoiceOver, Reduce Motion, width class) |

@MainActor @Observable
final class HostedEnvironment {
    private struct Look: Equatable {
        let textSize: DynamicTypeSize
        let weight: LegibilityWeight?
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast
        let voiceOver: Bool
        let reducesMotion: Bool
        let reducesTransparency: Bool
        let width: UserInterfaceSizeClass?
        let height: UserInterfaceSizeClass?

        init(_ values: EnvironmentValues) {
            textSize = values.dynamicTypeSize
            weight = values.legibilityWeight
            scheme = values.colorScheme
            contrast = values.colorSchemeContrast
            voiceOver = values.accessibilityVoiceOverEnabled
            reducesMotion = values.accessibilityReduceMotion
            reducesTransparency = values.accessibilityReduceTransparency
            width = values.horizontalSizeClass
            height = values.verticalSizeClass
        }
    }

    private(set) var values: EnvironmentValues?
    @ObservationIgnored private var look: Look?

    func follow(_ values: EnvironmentValues) {
        let look = Look(values)
        guard self.look != look else { return }
        self.look = look
        self.values = values
    }
}

struct Hosted<Content: View>: View {
    let environment: HostedEnvironment
    let content: Content

    var body: some View {
        if let values = environment.values { content.environment(\.self, values) }
    }
}
