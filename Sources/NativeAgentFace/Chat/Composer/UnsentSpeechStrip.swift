import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `UnsentSpeechStrip.swift` | Words said into this conversation that were not sent: the real reason, the words to correct, Send and Discard, apart from the draft; a correction, a send or a discard that failed says so here and the words stay |

struct UnsentSpeechStrip: View {
    @Environment(AppModel.self) private var appModel
    let sessionId: String

    var body: some View {
        let rows = appModel.face.slot(.unsentSpeech).select("rows:\(sessionId)", as: UnsentSpeechFace.self) { face in
            face?.rows.filter { $0.session == sessionId } ?? []
        }
        VStack(spacing: ChatComposerTray.gap) {
            ForEach(rows) { row in
                UnsentSpeechRow(row: row)
            }
        }
        .padding(.bottom, rows.isEmpty ? 0 : ChatComposerTray.gap)
    }
}

private struct UnsentSpeechRow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var words: String
    @State private var isSavingWords = false
    @State private var doing: Doing?
    @State private var failed: String?
    @State private var issue: String?
    let row: UnsentSpeechFace.Row

    private enum Doing { case sending, discarding }

    init(row: UnsentSpeechFace.Row) {
        self.row = row
        _words = State(initialValue: row.correction?.text ?? row.text)
    }

    private var unsaved: String? {
        isSavingWords ? nil : (failed ?? row.correction?.issue).map { "That correction is not saved: " + $0 }
    }

    var body: some View {
        let isSolid = reduceTransparency || quietOffscreenRead
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Text("Not sent. " + row.reason)
                .font(ShellType.caption)
                .foregroundStyle(ShellInk.trouble)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                TextField("What you said", text: $words, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(ShellType.composer)
                    .lineLimit(1...6)
                    .onChange(of: words) { saveWords() }
                Button(doing == .discarding ? "Discarding…" : "Discard") { act(.discardUnsent(id: row.id), as: .discarding) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
                    .disabled(doing != nil)
                Button(doing == .sending ? "Sending…" : "Send") { act(.sendUnsent(id: row.id, text: words), as: .sending) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
                    .disabled(doing != nil || !ChatTranscriptPresentation.hasVisibleText(words))
            }
            if let issue { Text(issue).font(ShellType.caption).foregroundStyle(ShellInk.trouble).textSelection(.enabled) }
            if let unsaved {
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                    Text(unsaved).font(ShellType.caption).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
                    Button("Save again") { saveWords() }.buttonStyle(.shellPlain).font(ShellType.caption)
                }
            }
            if row.hasRecording {
                Text("The recording goes with these words.")
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
            }
        }
        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
        .padding(.vertical, NativeAgentShellLayout.plateInsets.top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSolid {
                RoundedRectangle(cornerRadius: ChatComposerTray.radius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            }
        }
        .glassEffect(isSolid ? .identity : HouseGlass.plate,
                     in: RoundedRectangle(cornerRadius: ChatComposerTray.radius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spoken message that was not sent")
    }

    private func saveWords() {
        guard !isSavingWords else { return }
        isSavingWords = true
        failed = nil
        let client = appModel.client
        Task {
            defer { isSavingWords = false }
            var edited: String
            repeat {
                edited = words
                do { try TranscriptFaceReply.acknowledged(try await client.act(.voice(.editUnsent(id: row.id, text: edited)))) }
                catch { failed = error.localizedDescription }
            } while words != edited && failed == nil
        }
    }

    private func act(_ command: VoiceAct, as started: Doing) {
        guard doing == nil else { return }
        doing = started
        issue = nil
        let client = appModel.client
        Task {
            defer { doing = nil }
            do { try TranscriptFaceReply.acknowledged(try await client.act(.voice(command))) }
            catch { issue = (started == .discarding ? "Not discarded: " : "Not sent: ") + error.localizedDescription }
        }
    }
}
