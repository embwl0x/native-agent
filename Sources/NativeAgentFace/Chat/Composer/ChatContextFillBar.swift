import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatContextFillBar.swift` | `ContextFillPresentation` window and percent words over the Shared usage, the ring's own words (`ComposerContextRing.words`) said in one place; missing measurements remain unavailable |

extension ContextFillPresentation {
    static func window(_ budget: Int) -> String? {
        budget > 0 ? NumberFormatter.localizedString(from: NSNumber(value: budget), number: .decimal) : nil
    }

    static func roundedPercent(_ value: Double) -> String {
        guard value.isFinite else { return "unavailable" }
        return String(format: "%.0f%%", value.rounded())
    }
}

extension AppModel {
    func contextStatus(_ session: String) -> SessionContextStatus? {
        face.slot(.settings).select("providers.context.\(session)", as: SettingsFace.self) {
            $0?.providers.sessions[session]?.context
        }
    }
}

struct ComposerContextRing: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hudSurfaced) private var hudSurfaced
    private var status: SessionContextStatus? { appModel.contextStatus(sessionId) }

    static func words(_ status: SessionContextStatus?) -> String? {
        guard let status, status.budget > 0 else { return nil }
        return (status.context_loaded == true ? "" : "~") + ContextFillPresentation.roundedPercent(ContextFillPresentation.usage(status).percent)
    }

    private var usage: ContextFillPresentation.Usage {
        guard let status else { return .init(percent: 0, fillFraction: 0) }
        return ContextFillPresentation.usage(status)
    }

    private var ringColor: AnyShapeStyle {
        let pct = usage.percent
        return pct >= 60 ? AnyShapeStyle(ShellInk.trouble) : AnyShapeStyle(ShellInk.quiet)
    }

    private var helpText: String {
        guard let status else {
            let sessionId = sessionId
            return appModel.face.slot(.settings).select("providers.contextIssue.\(sessionId)", as: SettingsFace.self) {
                $0?.providers.sessions[sessionId]?.error
            }
                ?? "Context usage unavailable; no matching provider measurement has loaded."
        }
        let used = NumberFormatter.localizedString(from: NSNumber(value: status.used_tokens), number: .decimal)
        guard let window = ContextFillPresentation.window(status.budget) else { return "Context: \(used) tokens; window unknown" }
        let source = "last observed input on \(status.model)"
        return "Context: \(used) of \(window) tokens (\(ContextFillPresentation.roundedPercent(usage.percent))); \(source)."
    }

    var body: some View {
        let said = helpText
        HStack(spacing: NativeAgentSpacing.xs) {
            if !hudSurfaced {
                Text("Context")
                    .font(ShellType.labelMedium)
            }
            if status == nil {
                Circle()
                    .stroke(ShellInk.quiet, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                    .frame(width: 11, height: 11)
            } else {
                ZStack {
                    Circle().stroke(NativeAgentShell.hairline, lineWidth: 1.5)
                    Circle()
                        .trim(from: 0, to: usage.fillFraction)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(
                            Animation.respecting(NativeAgentMotion.standard, reduceMotion: reduceMotion),
                            value: usage.fillFraction
                        )
                }
                .frame(width: 11, height: 11)
            }
            if let words = Self.words(status) {
                Text(words)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.quiet)
                    .monospacedDigit()
            }
        }
        .fixedSize()
        .help(said)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(said)
    }
}
