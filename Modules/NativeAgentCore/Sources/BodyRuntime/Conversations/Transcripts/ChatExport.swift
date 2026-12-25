import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatExport.swift` | Render conversation and message Markdown exports, each shown view as its title, time and text or table |

public enum ChatExport {
    public static func export(
        session: ChatSession?,
        sessionId: String,
        messages: [ChatMessage],
        gap: TranscriptGap?,
        views: [String: ViewDrawing],
        exportedAt: Date = Date(),
        destinationDirectory: URL? = nil
    ) async throws -> ChatExportResult {
        try await Task.detached(priority: .userInitiated) {
            guard !sessionId.isEmpty else { throw ChatExportError.noActiveSession }
            guard !messages.isEmpty else { throw ChatExportError.noMessages }
            let downloadsDir: URL
            if let destinationDirectory { downloadsDir = destinationDirectory }
            else {
                guard let standard = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                    throw ChatExportError.downloadsUnavailable
                }
                downloadsDir = standard
            }

            let timestamp = fileTimestamp(exportedAt)
            let safeSessionId = safeFilesystemSessionId(sessionId)
            let fileURL = downloadsDir.appendingPathComponent(
                "\(InstallPaths.current.name("NativeAgent"))-chat-\(safeSessionId)-\(timestamp)-\(UUID().uuidString).md")
            let assets = fileURL.deletingPathExtension().appendingPathExtension("assets")
            var imagePaths: [String: String] = [:]
            var unavailableImages: [String: String] = [:]
            var unavailableDetails: [String] = []
            do {
                for message in messages {
                    if message.role == "system" && message.content.hasPrefix("[tool:") { continue }
                    for attachment in message.metadata?.attachments ?? [] where attachment.type == "image" {
                        guard imagePaths[attachment.id] == nil, unavailableImages[attachment.id] == nil else { continue }
                        let label = attachment.name ?? attachment.id
                        guard let path = attachment.path, !path.isEmpty else {
                            let detail = "\(label): no saved file"
                            unavailableImages[attachment.id] = detail
                            unavailableDetails.append(detail)
                            continue
                        }
                        let source = URL(fileURLWithPath: path)
                        let name = UUID().uuidString + "." + safeFilesystemSessionId(source.pathExtension)
                        let destination = assets.appendingPathComponent(name)
                        do {
                            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
                            try FileManager.default.copyItem(at: source, to: destination)
                            imagePaths[attachment.id] = assets.lastPathComponent + "/" + name
                        } catch {
                            try? FileManager.default.removeItem(at: destination)
                            let detail = "\(label): \(error.localizedDescription)"
                            unavailableImages[attachment.id] = detail
                            unavailableDetails.append(detail)
                        }
                    }
                }
                let markdown = sessionMarkdown(session: session, sessionId: sessionId, messages: messages, gap: gap, views: views,
                                               exportedAt: exportedAt, imagePaths: imagePaths,
                                               unavailableImages: unavailableImages)
                try markdown.write(to: fileURL, atomically: true, encoding: .utf8)
                return ChatExportResult(url: fileURL, unavailableImages: unavailableDetails)
            } catch {
                if FileManager.default.fileExists(atPath: assets.path) { try? FileManager.default.removeItem(at: assets) }
                throw error
            }
        }.value
    }

    public static func sessionMarkdown(
        session: ChatSession?,
        sessionId: String,
        messages: [ChatMessage],
        gap: TranscriptGap?,
        views: [String: ViewDrawing],
        exportedAt: Date,
        imagePaths: [String: String] = [:],
        unavailableImages: [String: String] = [:]
    ) -> String {
        let title = (session?.title ?? "chat").replacingOccurrences(of: "/", with: "-")
        var markdown = "# \(title)\n\n"
        markdown += "_Session: \(sessionId) - Exported: \(NativeTimestampFormat.plainZulu(exportedAt))_\n\n"
        let unread = "_\(TranscriptGap.words)_\n\n"
        if let gap, gap.after == nil { markdown += unread }
        for message in messages {
            if message.role != "system" || !message.content.hasPrefix("[tool:") {
                markdown += messageMarkdown(message, imagePaths: imagePaths, unavailableImages: unavailableImages)
            }
            for view in message.metadata?.views ?? [] { markdown += viewMarkdown(view, views[view.showing]) }
            if let gap, gap.after == message.id { markdown += unread }
        }
        return markdown
    }

    public static func messageMarkdown(
        _ message: ChatMessage, imagePaths: [String: String] = [:], unavailableImages: [String: String] = [:]
    ) -> String {
        let role = message.role.capitalized
        let said = WordlessMessage.spoken(message.content, attached: message.metadata?.attachments?.isEmpty == false)
        var out = message.metadata?.inHand.map { "> \($0.shown)\n\n" } ?? ""
        out += "**\(role):**"
        let attachments = message.metadata?.attachments ?? []
        let passages = TranscriptPlace.passages(said, places: attachments.map(\.wordsBefore))
        var isListing = false
        for (index, passage) in passages.enumerated() {
            switch passage {
            case .words(let words):
                out += (index == 0 ? " " : isListing ? "\n" : "") + words + "\n\n"
                isListing = false
            case .thing(let thing):
                if index == 0 { out += "\n\n" }
                isListing = true
                let attachment = attachments[thing]
                let label = attachment.name ?? attachment.id
                if attachment.type == "image" {
                    if let detail = unavailableImages[attachment.id] {
                        out += "- image unavailable: \(detail)\n"
                        continue
                    }
                    let target = imagePaths[attachment.id] ?? label
                    guard let escaped = target.addingPercentEncoding(withAllowedCharacters:
                        CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")) else {
                        out += "- image unavailable: its export target could not be encoded\n"
                        continue
                    }
                    out += "![image](\(escaped))\n"
                } else {
                    out += "- attachment: \(label) (\(attachment.mime ?? "application/octet-stream"))\n"
                }
            }
        }
        if passages.isEmpty { out += "\n\n" } else if isListing { out += "\n" }
        return out
    }

    private static func viewMarkdown(_ view: ShownView, _ drawing: ViewDrawing?) -> String {
        guard let drawing else { return ViewDrawing.missing(view) + "\n\n" }
        let face = PartFace(line: drawing.face.line, sections: drawing.face.sections)
        return "**\(drawing.view.title)** (as of \(NativeTimestampFormat.plainZulu(drawing.ended ?? drawing.at)))\n\n"
            + face.text(lineLimit: 4_000).split(separator: "\n").joined(separator: "  \n") + "\n\n"
    }

    private static func fileTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.timeZone = TimeZone.current
        return formatter.string(from: date)
    }

    private static func safeFilesystemSessionId(_ sessionId: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        let scalars = sessionId.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(scalars)
        return cleaned.isEmpty ? "session" : String(cleaned.prefix(64))
    }
}
