import Foundation
import AppKit
import NativeAgentShared

// Blueprint: | `OAuthSignInButton.swift` | `OAuthSignInButton`: sign-in, CLI consent and persisted credential presentation |

import SwiftUI
struct OAuthSignInButton: View {
    @ViewBuilder static func accountButtons(offered: Bool = true) -> some View {
        OAuthSignInButton(provider: .chatgpt, offered: offered)
        OAuthSignInButton(provider: .anthropic, offered: offered)
        OAuthSignInButton(provider: .xai, offered: offered)
    }

    let provider: OAuthProvider
    var offered = true
    @Environment(AppModel.self) private var appModel

    private var authStatus: ProviderSignInStatus? {
        appModel.face.slot(.settings).select("providers.oauth.\(provider.id)", as: SettingsFace.self) {
            $0?.providers.snapshot?.oauthStatuses[provider.id]
        }
    }
    private var status: OAuthSignInPresentation.State {
        flowTask != nil ? .running : (authStatus?.isSignedIn == true ? .complete : .idle)
    }
    @State private var lastError: String? = nil
    private var authStatusText: String? { authStatus?.detail }
    @State private var flowTask: Task<Void, Never>? = nil
    @State private var credentialOperationRunning = false
    private var cliSessionOffer: CodexCLISessionOffer? {
        provider.id == "openai_oauth_direct"
            ? appModel.face.slot(.settings).select("providers.cliOffer", as: SettingsFace.self) { $0?.providers.snapshot?.codexCLISessionOffer }
            : nil
    }
    @State private var showingCLIConsentRepairConfirmation = false
    @State private var cliConsentRepairMessage: String? = nil

    var body: some View {
        if offered || flowTask != nil || credentialOperationRunning { controls }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(spacing: NativeAgentSpacing.sm) {
                Button {
                    guard flowTask == nil, !credentialOperationRunning else { return }
                    flowTask = Task { await runFlow() }
                } label: {
                    HStack(spacing: NativeAgentSpacing.sm) {
                        if case .running = status {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: provider.iconSystemName)
                        }
                        Text(buttonControl.title)
                    }
                }
                .buttonStyle(.shellPlain)
                .shellControlSurface()
                .disabled(buttonControl.isDisabled || flowTask != nil || credentialOperationRunning)

                if buttonControl.showsCancel {
                    Button("Cancel", role: .cancel) {
                        flowTask?.cancel()
                    }
                    .buttonStyle(.shellPlain)
                }

                if status == .complete {
                    Button("Sign out") {
                        startCredentialAct(.signOutProvider(id: provider.id))
                    }
                    .buttonStyle(.shellPlain)
                    .disabled(flowTask != nil || credentialOperationRunning)
                }

                Spacer()
            }
            .font(ShellType.label)

            if let detail = buttonControl.guidance ?? authStatusText {
                Label(detail, systemImage: status == .complete ? "checkmark.seal.fill" : "key.fill")
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.secondary)
            }
            if let err = lastError ?? authStatus?.error {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.trouble)
            }
            if status != .complete, provider.id == "openai_oauth_direct",
               let offer = cliSessionOffer {
                switch offer {
                case .available(let email, let alreadyDeclined):
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                        Label(
                            email.map { "I found an existing Codex CLI sign-in on this Mac (\($0))." }
                                ?? "I found an existing Codex CLI sign-in on this Mac (~/.codex).",
                            systemImage: "terminal"
                        )
                        .font(ShellType.caption)
                        .foregroundStyle(NativeAgentShell.secondary)
                        HStack(spacing: NativeAgentSpacing.sm) {
                            Button("Use it") {
                                startCredentialAct(.decideCodexCLIConsent(allow: true))
                            }
                            .buttonStyle(.shellPlain)
                            .shellControlSurface()
                            if !alreadyDeclined {
                                Button("Ignore") {
                                    startCredentialAct(.decideCodexCLIConsent(allow: false))
                                }
                                .buttonStyle(.shellPlain)
                            }
                        }
                        .font(ShellType.label)
                    }
                    .padding(.top, NativeAgentSpacing.xs)
                    .disabled(status == .running || credentialOperationRunning)
                case .unavailable(let reason):
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                        Label("Codex CLI sign-in adoption is unavailable.", systemImage: "exclamationmark.triangle.fill")
                            .font(ShellType.captionSemibold)
                            .foregroundStyle(NativeAgentShell.trouble)
                        Text(reason)
                            .font(ShellType.caption)
                            .foregroundStyle(NativeAgentShell.secondary)
                        Button("Repair saved consent…") {
                            showingCLIConsentRepairConfirmation = true
                        }
                        .font(ShellType.label)
                        .buttonStyle(.shellPlain)
                        .shellControlSurface()
                    }
                    .padding(.top, NativeAgentSpacing.xs)
                    .disabled(status == .running || credentialOperationRunning)
                }
            }
            if credentialOperationRunning { ShellLoadingState(text: "Updating sign-in…") }
            if let cliConsentRepairMessage {
                Label(cliConsentRepairMessage, systemImage: "checkmark.circle")
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.secondary)
            }
        }
        .onDisappear {
            flowTask?.cancel()
        }
        .confirmationDialog(
            "Repair saved Codex CLI consent?",
            isPresented: $showingCLIConsentRepairConfirmation,
            titleVisibility: .visible
        ) {
            Button("Back up and reset") {
                startCredentialAct(.repairCodexCLIConsent) {
                    cliConsentRepairMessage = "I backed up and reset the saved consent. Choose Use it or Ignore again."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
                I'll keep the unreadable bytes in a backup, then reset only this consent decision. I won't change \
                or delete your Codex CLI sign-in.
                """)
        }
    }

    private var buttonControl: OAuthSignInPresentation.ButtonControl {
        OAuthSignInPresentation.buttonControl(
            providerDisplayShort: provider.displayShort,
            state: status
        )
    }


    @MainActor
    private func runFlow() async {
        defer { flowTask = nil }
        lastError = nil
        do {
            let result = try await appModel.committedFaceAct(.beginOAuth(provider: provider.id))
            if let failure = result.publicationFailure { appModel.systemToasts.push(error: failure.localizedDescription) }
        } catch {
            lastError = Task.isCancelled || error is CancellationError ? "Sign-in cancelled." : error.localizedDescription
        }
    }

    @MainActor
    private func startCredentialAct(_ act: FaceAct, onSuccess: (@MainActor () -> Void)? = nil) {
        guard !credentialOperationRunning, flowTask == nil else { return }
        credentialOperationRunning = true
        Task {
            defer { credentialOperationRunning = false }
            lastError = nil
            do {
                _ = try await appModel.committedFaceAct(act)
                onSuccess?()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

}


struct OAuthProvider {
    let id: String
    let displayShort: String
    let iconSystemName: String

    static let chatgpt = OAuthProvider(
        id: "openai_oauth_direct",
        displayShort: "ChatGPT",
        iconSystemName: "person.crop.circle.badge.checkmark"
    )

    static let anthropic = OAuthProvider(
        id: "anthropic_oauth_direct",
        displayShort: "Claude",
        iconSystemName: "brain.head.profile"
    )

    static let xai = OAuthProvider(
        id: "xai_oauth_direct",
        displayShort: "xAI Grok",
        iconSystemName: "sparkles"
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

    static func buttonControl(providerDisplayShort: String, state: State) -> ButtonControl {
        switch state {
        case .running:
            return ButtonControl(
                title: "Signing in…", isDisabled: true,
                showsCancel: true, guidance: "Finish signing in in your browser"
            )
        case .complete:
            return ButtonControl(
                title: "Re-authenticate \(providerDisplayShort)",
                isDisabled: false
            )
        case .idle:
            return ButtonControl(title: "Sign in with \(providerDisplayShort)", isDisabled: false)
        }
    }
}
