import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `SlackSocketModeLoop+Media.swift` | Readable Slack input and named attachment failures reach the same turn |

private final class SlackFileRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, SlackWebAPI.trustedFileURL(url.absoluteString) != nil else { return completionHandler(nil) }
        completionHandler(request)
    }
}

extension SlackSocketModeLoop {
    enum AttachmentFailure: Error {
        case missingMetadata, unsupported, typeMismatch, untrustedURL, unexpectedContent, oversized, empty, limit
        case permanent(Int), transient(String)

        var notice: String {
            switch self {
            case .missingMetadata:
                return "attachment_metadata_missing: Slack did not provide the file's kind or download URL. Upload the file again."
            case .unsupported:
                return "attachment_unsupported: Slack attachments support JPEG, PNG, GIF, WebP, PDF, TXT and Markdown. Send a supported file."
            case .typeMismatch:
                return "attachment_type_mismatch: The filename and Slack MIME type disagree. Upload the file with its correct name and type."
            case .untrustedURL:
                return "attachment_untrusted_url: Expected an HTTPS file address on files.slack.com. Upload the file directly to Slack."
            case .unexpectedContent:
                return "attachment_unexpected_content: Slack returned a redirect or HTML page instead of the file. Check file access in Slack."
            case .oversized:
                return "attachment_oversized: File exceeds the remaining byte limit (10 MB each, 20 MiB total). Send a smaller file."
            case .empty:
                return "attachment_empty: Slack returned no bytes. Upload a nonempty file."
            case .limit:
                return "attachment_limit: At most four files and 20 MiB total can be read. Send the remaining files in another message."
            case .permanent(let status):
                return "attachment_rejected: Slack download returned HTTP \(status). Check file access in Slack before sending it again."
            case .transient(let detail):
                return "attachment_download_failed: \(detail). Check the Slack connection before sending it again."
            }
        }
    }

    struct AttachmentHydration {
        let inbound: SlackInboundMessage
        let failures: [(index: Int, cause: AttachmentFailure)]
        var notice: String? {
            failures.isEmpty ? nil : failures.map { "Attachment \($0.index + 1): \($0.cause.notice)" }.joined(separator: "\n")
        }
    }

    func attachmentAwareReply(_ hydration: AttachmentHydration, original: SlackInboundMessage, sessionId: String,
                              turn: Turn) async throws -> SlackSocketModeReply {
        let inbound = hydration.inbound
        let notice = hydration.notice
        if inbound.text.isEmpty && inbound.attachments.isEmpty && inbound.shares.isEmpty {
            if let notice { return .prepared(.make(text: notice, uploads: [])) }
            throw SlackSocketModeError.api("No readable message was received. Send text or a supported attachment.")
        }
        let preview = replyPreview(for: original, sessionId: sessionId)
        let runID = turn.run
        let lease = SessionTurnDelivery.mount(dataRoot: dataRoot, sessionID: sessionId, runID: runID,
            recipient: .init(progress: noticeSink(for: original, preview: preview)))
        defer { SessionTurnDelivery.unmount(dataRoot: dataRoot, sessionID: sessionId, runID: runID, lease: lease) }
        let reply: SlackSocketModeReply
        do {
            reply = try await progressChatHandler(inbound, notice, sessionId, turn)
        } catch {
            await settle { await preview.finish() }
            throw error
        }
        await settle { await preview.finish() }
        return reply
    }

    func hydratingAttachments(_ inbound: SlackInboundMessage) async -> AttachmentHydration {
        var hydrated = inbound
        var failures: [(index: Int, cause: AttachmentFailure)] = []
        var remainingBytes = 20 * 1_024 * 1_024
        for (index, file) in inbound.files.enumerated() {
            guard index < 4, remainingBytes > 0 else { failures.append((index, .limit)); continue }
            do {
                let attachment = try await downloadInboundFile(
                    file,
                    anyKind: config.ingressPolicy.allowedUserIds.contains(inbound.userId),
                    maximumBytes: min(ChatAttachmentTypeResolver.fileByteLimit, remainingBytes)
                )
                remainingBytes -= attachment.byteSize
                hydrated.attachments.append(attachment)
            } catch {
                if Task.isCancelled || error is CancellationError { break }
                failures.append((index, (error as? AttachmentFailure) ?? .transient(Self.redact(error.localizedDescription))))
                await writeState([
                    "lastInboundAttachmentErrorAt": .string(NativeTimestampFormat.fractionalZulu(Date())),
                    "lastInboundAttachmentError": .string(Self.redact(String(describing: error))),
                ])
            }
        }
        return AttachmentHydration(inbound: hydrated, failures: failures)
    }

    private static func readableKind(of file: SlackInboundFile, mime: String) throws(AttachmentFailure) -> (type: String, mime: String) {
        let canonicalMIME = ["text/markdown", "text/x-markdown"].contains(mime) ? "text/plain" : mime
        let supported = ["jpg", "png", "gif", "webp", "pdf", "txt"].compactMap { ChatAttachmentTypeResolver.typeAndMime(forExtension: $0) }
        guard let resolved = supported.first(where: { $0.mime == canonicalMIME }) else { throw AttachmentFailure.unsupported }
        if let name = file.name.map({ ($0 as NSString).lastPathComponent }), let dot = name.lastIndex(of: ".") {
            let ext = name[name.index(after: dot)...].lowercased()
            guard ext != "docx" else { throw AttachmentFailure.unsupported }
            if let named = ChatAttachmentTypeResolver.typeAndMime(forExtension: ext == "markdown" ? "md" : ext), named != resolved {
                throw AttachmentFailure.typeMismatch
            }
        }
        return resolved
    }

    private func downloadInboundFile(
        _ file: SlackInboundFile,
        anyKind: Bool,
        maximumBytes: Int
    ) async throws -> MultimodalAttachment {
        let mime = file.mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard anyKind || !mime.isEmpty, let downloadURL = file.downloadURL, !downloadURL.isEmpty else { throw AttachmentFailure.missingMetadata }
        let resolved: (type: String, mime: String)
        do { resolved = try Self.readableKind(of: file, mime: mime) }
        catch {
            guard anyKind else { throw error }
            resolved = ChatAttachmentTypeResolver.kept
        }
        guard let url = SlackWebAPI.trustedFileURL(downloadURL) else { throw AttachmentFailure.untrustedURL }
        if let declared = file.byteSize, declared < 0 || declared > maximumBytes {
            throw AttachmentFailure.oversized
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Bearer \(config.botToken)", forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await session.bytes(for: request, delegate: SlackFileRedirect())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw AttachmentFailure.transient("Slack returned a non-HTTP response")
        }
        guard let finalURL = http.url, SlackWebAPI.trustedFileURL(finalURL.absoluteString) != nil else { throw AttachmentFailure.untrustedURL }
        if (300..<400).contains(http.statusCode) { throw AttachmentFailure.unexpectedContent }
        if !(200..<300).contains(http.statusCode) {
            if (400..<500).contains(http.statusCode), ![408, 425, 429].contains(http.statusCode) {
                throw AttachmentFailure.permanent(http.statusCode)
            }
            throw AttachmentFailure.transient("Slack download returned HTTP \(http.statusCode)")
        }
        if mime != "text/html", http.mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "text/html" { throw AttachmentFailure.unexpectedContent }
        if response.expectedContentLength > Int64(maximumBytes) {
            throw AttachmentFailure.oversized
        }
        var data = Data()
        data.reserveCapacity(min(file.byteSize ?? 0, maximumBytes))
        for try await byte in bytes {
            guard data.count < maximumBytes else {
                throw AttachmentFailure.oversized
            }
            data.append(byte)
        }
        guard !data.isEmpty else { throw AttachmentFailure.empty }
        return MultimodalAttachment(
            type: resolved.type,
            base64: data.base64EncodedString(),
            mime: resolved.mime,
            name: file.name,
            byteSize: data.count
        )
    }

    static func inboundShares(_ value: JSONValue?) -> [SlackInboundShare] {
        (value?.arrayValue ?? []).compactMap { value in
            guard let share = value.objectValue, share["is_share"] == .bool(true) || share["is_msg_unfurl"] == .bool(true),
                  let words = share["text"]?.stringValue.trimmedNonEmpty ?? share["fallback"]?.stringValue.trimmedNonEmpty else { return nil }
            return SlackInboundShare(writer: InHand.writer(share["author_name"]?.stringValue)
                ?? InHand.writer(share["author_id"]?.stringValue) ?? "someone whose name Slack did not give", words: words)
        }
    }

    static func inboundFiles(_ value: JSONValue?) -> [SlackInboundFile] {
        guard case .array(let rows)? = value else { return [] }
        return rows.map { value in
            let file = value.objectValue
            let bytes: Int? = {
                switch file?["size"] {
                case .int(let value)?: return Int(exactly: value)
                case .double(let value)?: return Int(exactly: value.rounded(.towardZero))
                default: return nil
                }
            }()
            return SlackInboundFile(
                downloadURL: file?["url_private_download"]?.stringValue ?? file?["url_private"]?.stringValue,
                mimeType: file?["mimetype"]?.stringValue,
                name: file?["name"]?.stringValue,
                byteSize: bytes
            )
        }
    }

    static func uploadable(_ attachments: [MultimodalAttachment]) -> [MultimodalAttachment] {
        attachments.filter { attachment in
            ["image", "file"].contains(attachment.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }
}
