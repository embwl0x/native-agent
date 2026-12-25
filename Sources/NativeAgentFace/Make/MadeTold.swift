import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeTold.swift` | `MadeTold`: under one made version, what the user said of it, each line pressed to see the spot it was said of, and the files it was made by, each opened to read; the words are asked of the body when the version is opened, so what was deleted from the conversation is not here |

struct MadeTold: View {
    private struct Ask: Equatable {
        let handle: String
        let said: [String]
    }

    let version: FaceMakeVersion
    let isTry: Bool
    let show: (FaceMakeVersion.Said) -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietCaptureSession) private var capture
    @State private var words: [String: String]?
    @State private var files: [String: String] = [:]
    @State private var open: String?
    @State private var issue: String?

    var body: some View {
        let said = version.said ?? [], by = version.madeBy ?? []
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if isTry { Text("A try I kept and didn't show you.").foregroundStyle(ShellInk.quiet) }
            if let issue { Text(issue).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            if let words {
                ForEach(said, id: \.message) { one in
                    let said = line(one, words[one.message])
                    if one.spot != nil {
                        Button { show(one) } label: { Text(said).lineLimit(2).multilineTextAlignment(.leading) }.buttonStyle(.shellPlain)
                    } else { Text(said).foregroundStyle(ShellInk.quiet).lineLimit(2).textSelection(.enabled) }
                }
            }
            ForEach(by, id: \.self) { name in
                FaceFoldRow(title: "Made by " + name, open: open == name) { open = open == name ? nil : name }
                if open == name, let text = files[name] {
                    ScrollView {
                        Text(text).font(ShellType.label.monospaced()).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(NativeAgentMotion.reveal())
                }
            }
        }
        .font(ShellType.label)
        .task(id: Ask(handle: version.handle, said: said.map(\.message))) {
            guard capture == nil, !said.isEmpty || !by.isEmpty else { return }
            await read()
        }
    }

    private func line(_ said: FaceMakeVersion.Said, _ words: String?) -> String {
        let moment = said.spot?.at.map { "At " + Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) + ": " } ?? ""
        return words.map { moment + "\u{201C}" + $0 + "\u{201D}" } ?? "What you said here is no longer in our chat."
    }

    private func read() async {
        do {
            let request = DeskCommandRequest(command: "piece.told", handle: version.reference, arguments: ["version": .string(version.version)])
            let told = try FaceWindowReply.value(await appModel.client.act(.deskCommand(request)))
            guard !Task.isCancelled, case .object(let fields) = told else { return }
            words = Self.strings(fields["said"])
            files = Self.strings(fields["made_by"])
            issue = nil
        } catch {
            if !Task.isCancelled { issue = "What was said of this couldn't be read: " + error.localizedDescription }
        }
    }

    private static func strings(_ value: PartFace.Value?) -> [String: String] {
        guard case .object(let fields)? = value else { return [:] }
        return fields.compactMapValues(\.stringValue)
    }
}
