import NativeAgentShared
import SwiftUI
// Blueprint: | `CodexCLIOfferView.swift` | `CodexCLIOfferView`: the Codex CLI sign-in found on this Mac, offered as another way into ChatGPT (use it or ignore it), and the repair of its unreadable saved consent |

struct CodexCLIOfferView: View {
    let flow: OAuthSignInFlow
    @Environment(AppModel.self) private var appModel
    @State private var confirmingRepair = false
    @State private var repaired: String?

    static func offer(in appModel: AppModel) -> CodexCLISessionOffer? {
        appModel.face.slot(.settings).select("providers.cliOffer", as: SettingsFace.self) { $0?.providers.snapshot?.codexCLISessionOffer }
    }

    var body: some View {
        if let offer = Self.offer(in: appModel) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                switch offer {
                case .available(let email, let alreadyDeclined):
                    Text(email.map { "I found a Codex CLI sign-in on this Mac (\($0)). I can use it instead of a new sign-in." }
                        ?? "I found a Codex CLI sign-in on this Mac (~/.codex). I can use it instead of a new sign-in.")
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: NativeAgentSpacing.sm) {
                        Button("Use it") { flow.act(.decideCodexCLIConsent(allow: true), appModel) }
                            .buttonStyle(.shellPlain)
                            .shellControlSurface()
                        if !alreadyDeclined {
                            Button("Ignore") { flow.act(.decideCodexCLIConsent(allow: false), appModel) }
                                .buttonStyle(.shellPlain)
                        }
                    }
                    .font(ShellType.labelMedium)
                case .unavailable(let reason):
                    Text("I can't use the Codex CLI sign-in on this Mac.")
                        .font(ShellType.labelMedium)
                        .foregroundStyle(ShellInk.trouble)
                    Text(reason)
                        .font(ShellType.caption)
                        .foregroundStyle(ShellInk.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Repair saved consent…") { confirmingRepair = true }
                        .font(ShellType.labelMedium)
                        .buttonStyle(.shellPlain)
                        .shellControlSurface()
                }
                if let repaired {
                    Text(repaired).font(ShellType.caption).foregroundStyle(ShellInk.quiet)
                }
            }
            .disabled(flow.busy)
            .confirmationDialog("Repair saved Codex CLI consent?", isPresented: $confirmingRepair, titleVisibility: .visible) {
                Button("Back up and reset") {
                    flow.act(.repairCodexCLIConsent, appModel) {
                        repaired = "I backed up and reset the saved consent. Choose Use it or Ignore again."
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
    }
}
