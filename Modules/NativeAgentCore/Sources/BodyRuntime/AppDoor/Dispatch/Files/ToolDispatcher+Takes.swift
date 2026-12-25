import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+Takes.swift` | What the agent made and then opened to look at is kept in Make as a try: a read that showed a picture, a film or a sound that a command of this conversation wrote, with the text files that command named, or its words when it named none, and the read says which try it is |

extension ToolDispatcher {
    func kept(_ read: JSONValue, turn: Turn) async -> JSONValue {
        guard let session = turn.verifiedSessionID ?? turn.session, var fields = read.objectValue else { return read }
        if let files = fields["files"]?.arrayValue {
            var rows: [JSONValue] = []
            for file in files {
                guard var row = file.objectValue, let result = row["result"] else { rows.append(file); continue }
                row["result"] = await kept(result, in: session, turn: turn)
                rows.append(.object(row))
            }
            fields["files"] = .array(rows)
            return .object(fields)
        }
        return await kept(read, in: session, turn: turn)
    }

    private func kept(_ read: JSONValue, in session: String, turn: Turn) async -> JSONValue {
        guard var fields = read.objectValue, fields["ok"] != .bool(false), let path = fields["path"]?.stringValue,
              fields["image_pixels"] == .bool(true) || fields["sound"]?.objectValue != nil else { return read }
        let file = URL(fileURLWithPath: path), making = await BodyCommands.shared.making(file, in: session, dataRoot: dataRoot)
        guard making.isMade else { return read }
        do {
            var sources: [URL] = [], words: URL?
            defer { if let words { try? FileManager.default.removeItem(at: words.deletingLastPathComponent()) } }
            if let command = making.by {
                for named in command.files(besides: file) where !FileReadSourceMaterial.isBinary(path: named.path) {
                    if case .success(let admitted) = await SecurityCenter.fencedAttachment(named.path, dataRoot: dataRoot, turn: turn) { sources.append(admitted) }
                }
                if sources.isEmpty {
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("command-" + UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    let own = folder.appendingPathComponent("command.sh")
                    words = own
                    try Data(TurnTraceRedactor.redactText(command.words).utf8).write(to: own)
                    sources = [own]
                }
            }
            guard let take = try MakeStudio(dataRoot: dataRoot).take(file, by: sources,
                for: MakeStudio.Reason(item: WorkConversation.handle(session), conversation: session)) else { return read }
            fields["take"] = .string("piece:\(take.ref)@\(take.n)")
        } catch { fields["take_error"] = .string("I could not keep this try in Make: " + error.localizedDescription) }
        return .object(fields)
    }
}
