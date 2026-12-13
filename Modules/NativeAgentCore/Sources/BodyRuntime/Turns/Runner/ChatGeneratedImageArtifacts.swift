import CryptoKit
import Foundation
import MacNerves
import PersistenceCore
import DeskCore
import UniformTypeIdentifiers

// Blueprint: | `ChatGeneratedImageArtifacts.swift` | `ChatGeneratedImageArtifacts`; Receipt-backed reply images |

public enum ChatGeneratedImageArtifacts {
    public static func attachments(
        from dispatches: [TurnEngineResult.ToolDispatchRecord],
        chosen: [String] = [],
        dataRoot: URL
    ) -> [MultimodalAttachment] {
        var out: [MultimodalAttachment] = []
        var seen: Set<String> = []
        let generated = dispatches.flatMap { generations($0.ranCall.tool, $0.ranCall.input, $0.result) }
            .flatMap { attachments(fromToolResult: $0, dataRoot: dataRoot) }
        for attachment in generated + chosen.compactMap({ attachment(URL(fileURLWithPath: $0)) })
            where attachment.path.map({ seen.insert($0).inserted }) == true {
            out.append(attachment)
        }
        return out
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
        guard FileManager.default.fileExists(atPath: url.path), let mime = imageMimeType(for: url) else { return nil }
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

    static func saveReplyImage(_ bytes: Data, mediaType: String, dataRoot: URL) throws -> URL {
        guard let ext = UTType(mimeType: mediaType)?.preferredFilenameExtension else {
            throw CocoaError(.fileWriteUnknown)
        }
        let directory = generatedDirectory(NativeAgentWorkspaceRoot.canonicalFileURL(dataRoot))
        let file = directory.appendingPathComponent("\(replyImageStem(SHA256.hash(data: bytes))).\(ext)")
        guard NativeAgentWorkspaceRoot.canonicalFileURL(file).path == file.path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bytes.write(to: file, options: .atomic)
        }
        return file
    }

    @concurrent static func matchesSavedReplyImage(_ file: URL, selectedPath: String) async -> Bool {
        guard file.path == selectedPath, let handle = try? FileSystemActions.openRegularReadHandle(file) else { return false }
        defer { try? handle.close() }
        var digest = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                try Task.checkCancellation()
                digest.update(data: chunk)
            }
            return file.deletingPathExtension().lastPathComponent == replyImageStem(digest.finalize())
        } catch { return false }
    }

    private static func replyImageStem(_ digest: SHA256.Digest) -> String {
        "reply-" + digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func generatedDirectory(_ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("generated_images", isDirectory: true).standardizedFileURL
    }

    static func imageMimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "heic": return "image/heic"
        default: return nil
        }
    }

    private static func fileByteSize(_ url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    private static func stableAttachmentId(for url: URL) -> String {
        "image-" + SHA256.hash(data: Data(url.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
