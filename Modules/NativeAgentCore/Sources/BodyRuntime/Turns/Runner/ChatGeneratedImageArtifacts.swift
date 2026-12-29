import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
import UniformTypeIdentifiers

// Blueprint: | `ChatGeneratedImageArtifacts.swift` | `ChatGeneratedImageArtifacts`; the pictures and files a reply carries, in the order shown and each at its place, each picture backed by its receipt and each file by the copy taken when it was allowed |

public enum ChatGeneratedImageArtifacts {
    public static func attachments(
        from dispatches: [TurnEngineResult.ToolDispatchRecord],
        shown: [TurnCheckpoint.ReplyChoice] = [],
        dataRoot: URL
    ) -> [MultimodalAttachment] {
        var out: [MultimodalAttachment] = []
        var seen: Set<String> = []
        for attachment in attachments(shown) + dispatches.flatMap({ made($0.ranCall.tool, $0.ranCall.input, $0.result, dataRoot: dataRoot) })
            where attachment.path.map({ seen.insert($0).inserted }) == true {
            out.append(attachment)
        }
        return out
    }

    static func attachments(_ shown: [TurnCheckpoint.ReplyChoice]) -> [MultimodalAttachment] {
        shown.compactMap { choice in
            var attachment = replyAttachment(URL(fileURLWithPath: choice.path))
            attachment?.wordsBefore = choice.wordsBefore
            attachment?.shape = choice.shape
            attachment?.made = choice.made
            return attachment
        }
    }

    static func made(_ tool: String, _ input: [String: JSONValue], _ result: JSONValue, dataRoot: URL) -> [MultimodalAttachment] {
        generations(tool, input, result).flatMap { attachments(fromToolResult: $0, dataRoot: dataRoot) }
    }

    private static func generations(_ tool: String, _ input: [String: JSONValue], _ result: JSONValue) -> [JSONValue] {
        guard case .object(let fields) = result else { return [] }
        if let kept = fields["generatedImages"] { return [.object(["images": kept])] }
        if case .array(let calls)? = fields["calls"] {
            let said = CallLedger.texts(.object(fields.filter { $0.key != "calls" }))
            return calls.flatMap { row -> [JSONValue] in
                guard case .object(let ran) = CallLedger.shown(CallLedger.published(row), naming: said), let action = ran["call"] else { return [] }
                let made: JSONValue = .object(["images": ran["artifacts"]?.objectValue?["images"] ?? .array([])])
                return generations(ToolNameAliases.ranTool("app", input: ["action": action]), [:], made)
            }
        }
        guard case .array(let receipts)? = fields["receipts"] else {
            return tool == "image_generate" ? [result] : []
        }
        guard case .array(let entries)? = input["actions"] else {
            return receipts.flatMap { generations(tool, input, $0) }
        }
        return zip(entries, receipts).flatMap { entry, receipt -> [JSONValue] in
            guard case .object(let call) = entry else { return [] }
            let ran = ToolNameAliases.ranCall("app", input: call)
            return generations(ran.tool, ran.input, receipt)
        }
    }

    public static func generatedImages(_ tool: String, _ input: [String: JSONValue], _ result: JSONValue) -> [JSONValue] {
        generations(tool, input, result).flatMap { generation -> [JSONValue] in
            guard case .object(let fields) = generation, case .array(let images)? = fields["images"] else { return [] }
            return images
        }
    }

    public static func attachments(
        fromToolResult value: JSONValue,
        dataRoot: URL
    ) -> [MultimodalAttachment] {
        guard case .object(let object) = value else { return [] }
        guard case .array(let images)? = object["images"] else { return [] }
        let generatedRoot = generatedDirectory(dataRoot).path

        var out: [MultimodalAttachment] = []
        for image in images {
            guard case .object(let imageObject) = image,
                  case .string(let rawPath)? = imageObject["path"] else {
                continue
            }
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard NativeAgentWorkspaceRoot.relativePath(url.path, under: generatedRoot) != nil else { continue }
            let name: String?
            if case .string(let filename)? = imageObject["filename"],
               !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                name = nil
            }
            if let attachment = attachment(url, name: name,
                    byteSize: imageObject["byteSize"]?.integerValue.flatMap(Int.init(exactly:)) ?? imageObject["byte_size"]?.integerValue.flatMap(Int.init(
                        exactly:))) {
                out.append(attachment)
            }
        }
        return out
    }

    public static func attachment(_ url: URL, name: String? = nil, byteSize: Int? = nil) -> MultimodalAttachment? {
        guard FileManager.default.fileExists(atPath: url.path), let mime = VerifiedImageRead.imageMIME(forExtension: url.pathExtension) else { return nil }
        return MultimodalAttachment(
            id: stableAttachmentId(for: url),
            type: "image",
            base64: "",
            mime: mime,
            name: name ?? url.lastPathComponent,
            byteSize: fileByteSize(url) ?? byteSize ?? 0,
            path: url.path
        )
    }

    static func replyAttachment(_ url: URL) -> MultimodalAttachment? {
        let sheet = FileSystemActions.Original.sheetID(url.path) != nil && url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "replies"
        if let image = attachment(url, name: sheet ? "Pictures." + url.pathExtension : nil) { return image }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return MultimodalAttachment(
            id: "file-" + stableAttachmentId(for: url), type: "file", base64: "",
            mime: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
            name: url.lastPathComponent, byteSize: fileByteSize(url) ?? 0, path: url.path)
    }

    static func checkReply(_ file: URL) throws {
        guard fileByteSize(file) ?? 0 > 0 else {
            throw MakeStudio.Refusal(reason: "empty_file", message: "\(file.lastPathComponent) is empty, so there is nothing to send. Nothing was attached.")
        }
    }

    static func replyCopy(_ bytes: Data, named name: String, dataRoot: URL) throws -> URL {
        try KeptCopy.write(bytes, named: name, in: repliesFolder(dataRoot))
    }

    @concurrent static func replyCopy(of file: URL, dataRoot: URL) async throws -> URL {
        try checkReply(file)
        return try KeptCopy.clone(file, named: file.lastPathComponent, in: repliesFolder(dataRoot))
    }

    static func sheetMap(_ file: URL, dataRoot: URL) -> FileSystemActions.PictureSheet.Map? {
        guard let id = FileSystemActions.Original.sheetID(file.path),
              file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == repliesFolder(dataRoot).path,
              let map = ProviderToolResultRecoveryStore.sheet(id, dataRoot: dataRoot),
              InHand.Rendition.chat(map.digest).matches(file) else { return nil }
        return map
    }

    private static func repliesFolder(_ dataRoot: URL) -> URL {
        generatedDirectory(NativeAgentWorkspaceRoot.canonicalFileURL(dataRoot)).appendingPathComponent("replies", isDirectory: true)
    }

    @concurrent static func replyCopyStands(_ choice: TurnCheckpoint.ReplyChoice, dataRoot: URL) async -> Bool {
        let file = URL(fileURLWithPath: choice.path)
        if KeptCopy.stands(file) { return true }
        guard choice.fromTurnImage, FileManager.default.fileExists(atPath: file.path),
              let place = NativeAgentWorkspaceRoot.relativePath(file.standardizedFileURL.path, under: generatedDirectory(dataRoot).path) else { return false }
        return !place.hasPrefix("replies/")
    }

    private static func generatedDirectory(_ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("generated_images", isDirectory: true).standardizedFileURL
    }

    private static func fileByteSize(_ url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    private static func stableAttachmentId(for url: URL) -> String {
        "image-" + SHA256Hex.of(utf8: url.path, prefixBytes: 12)
    }
}

extension ReplyChoices {
    func show(madeBy tool: String, _ input: [String: JSONValue], _ result: JSONValue, dataRoot: URL, turn: Turn) async {
        for made in ChatGeneratedImageArtifacts.made(tool, input, result, dataRoot: dataRoot) {
            if let path = made.path { await choose(path, fromTurnImage: true) }
        }
        await show(for: turn)
    }
}
