import NativeAgentShared
import SwiftUI
// Blueprint: | `AccountSignInList.swift` | `AccountSignInList`: the accounts that connect in one press, a sign-in already on this Mac first, then every browser sign-in |

struct AccountSignInList: View {
    var offered = true
    @Environment(AppModel.self) private var appModel
    var body: some View {
        let found = appModel.signInFlow(for: .chatgpt)
        if offered, OAuthSignInPresentation.status(of: .chatgpt, in: appModel)?.isSignedIn != true {
            CodexCLIOfferView(flow: found)
        }
        ForEach(OAuthProvider.browser, id: \.id) { OAuthSignInButton(provider: $0, offered: offered) }
    }
}
