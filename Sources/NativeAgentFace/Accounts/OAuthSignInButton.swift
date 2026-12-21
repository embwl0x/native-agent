import Foundation
import AppKit
import NativeAgentShared

// Blueprint: | `OAuthSignInButton.swift` | `OAuthSignInButton`: the inline browser sign-in (first run, the empty chat) on an `OAuthSignInFlow`, its words in `OAuthSignInPresentation`, and the `OAuthProvider` accounts that sign in that way |

import SwiftUI
struct OAuthSignInButton: View {
    @ViewBuilder static func accountButtons(offered: Bool = true) -> some View {
        OAuthSignInButton(provider: .chatgpt, offered: offered)
        OAuthSignInButton(provider: .xai, offered: offered)
    }

    let provider: OAuthProvider
    var offered = true
    @Environment(AppModel.self) private var appModel
    @State private var flow: OAuthSignInFlow

    init(provider: OAuthProvider, offered: Bool = true) {
        self.provider = provider
        self.offered = offered
        _flow = State(initialValue: OAuthSignInFlow(provider: provider))
    }

    private var authStatus: ProviderSignInStatus? { OAuthSignInPresentation.status(of: provider, in: appModel) }
    private var state: OAuthSignInPresentation.State {
        flow.running ? .running : (authStatus?.isSignedIn == true ? .complete : .idle)
    }

    var body: some View {
        if offered || flow.busy { controls }
    }

    private var controls: some View {
        let words = OAuthSignInPresentation.buttonControl(providerDisplayShort: provider.displayShort, state: state)
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(spacing: NativeAgentSpacing.sm) {
                Button { flow.start(appModel) } label: {
                    HStack(spacing: NativeAgentSpacing.sm) {
                        if state == .running { ProgressView().controlSize(.small) }
                        Text(words.title)
                    }
                    .frame(minHeight: NativeAgentShellLayout.glyphButtonSize)
                }
                .buttonStyle(.shellPlain)
                .shellControlSurface()
                .disabled(words.isDisabled || flow.busy)
                if words.showsCancel {
                    Button("Cancel", role: .cancel) { flow.cancel() }
                        .buttonStyle(.shellPlain)
                }
                Spacer(minLength: 0)
            }
            .font(ShellType.labelMedium)
            if let detail = words.guidance ?? authStatus?.detail {
                Text(detail)
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = flow.lastError ?? authStatus?.error {
                Text(error)
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.trouble)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if state != .complete, provider.id == OAuthProvider.chatgpt.id {
                CodexCLIOfferView(flow: flow)
            }
        }
        .onDisappear { flow.cancel() }
    }
}

struct OAuthProvider: Equatable {
    let id: String
    let displayShort: String

    static let chatgpt = OAuthProvider(
        id: "openai_oauth_direct",
        displayShort: "ChatGPT"
    )

    static let anthropic = OAuthProvider(
        id: "anthropic_oauth_direct",
        displayShort: "Claude"
    )

    static let xai = OAuthProvider(
        id: "xai_oauth_direct",
        displayShort: "xAI Grok"
    )
}

enum OAuthSignInPresentation {
    enum State: Equatable {
        case idle
        case running
        case complete
    }

    struct ButtonControl: Equatable {
        let title: String
        let isDisabled: Bool
        var showsCancel: Bool = false
        var guidance: String? = nil
    }

    @MainActor static func status(of provider: OAuthProvider, in appModel: AppModel) -> ProviderSignInStatus? {
        appModel.face.slot(.settings).select("providers.oauth.\(provider.id)", as: SettingsFace.self) {
            $0?.providers.snapshot?.oauthStatuses[provider.id]
        }
    }

    static func buttonControl(providerDisplayShort: String, state: State) -> ButtonControl {
        switch state {
        case .running:
            return ButtonControl(
                title: "Signing in…", isDisabled: true,
                showsCancel: true, guidance: "Finish signing in in your browser. I'll pick it up here."
            )
        case .complete:
            return ButtonControl(title: "Sign in to \(providerDisplayShort) again", isDisabled: false)
        case .idle:
            return ButtonControl(title: "Sign in with \(providerDisplayShort)", isDisabled: false)
        }
    }
}
