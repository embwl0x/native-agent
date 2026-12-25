import NativeAgentShared
import SwiftUI
// Blueprint: | `ProviderPrimaryButtonStyle.swift` | `ProviderPrimaryButtonStyle`: the setup sheet's primary on the one main button (`NativeAgentMainButton`) fill, which, while it cannot act yet, keeps its fill at half strength so it still reads as the button that will act |

struct ProviderPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ProviderPrimaryButtonBody(configuration: configuration)
    }
}

private struct ProviderPrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        NativeAgentMainButton().makeBody(configuration: configuration)
            .environment(\.isEnabled, true)
            .opacity(isEnabled ? 1 : 0.45)
    }
}
