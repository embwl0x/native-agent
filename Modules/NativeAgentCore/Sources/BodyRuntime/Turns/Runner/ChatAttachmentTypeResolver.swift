import Foundation
import NativeAgentShared

// Blueprint: | `ChatAttachmentTypeResolver.swift` | `ChatAttachmentTypeResolver`; Bounded off-main attachment admission |

public extension ChatAttachmentTypeResolver {
    static func readAttachmentFile(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bound = fileByteLimit + 1
        var data = Data()
        while data.count < bound {
            guard let chunk = try handle.read(upToCount: bound - data.count),
                  !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return data
    }

    struct AttachmentRefusal: Error, Sendable {
        public let message: String
        public init(message: String) { self.message = message }
    }

    static func attachmentKind(
        _ url: URL, resolveType: (String) -> (type: String, mime: String)?
    ) -> Result<(type: String, mime: String), AttachmentRefusal> {
        let ext = url.pathExtension.lowercased()
        guard let attachmentInfo = resolveType(ext) else {
            return .failure(.init(message: "Unsupported file type: \(ext.isEmpty ? "(no extension)" : ext)"))
        }
        let attrs = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if attrs?.isDirectory == true {
            return .failure(.init(message: "\(url.lastPathComponent) is a folder. I can take folders in Mac chat."))
        }
        if let attrs, let size = attrs.fileSize, size > fileByteLimit {
            return .failure(.init(message: "File too large (limit: 10 MB): \(url.lastPathComponent)"))
        }
        return .success(attachmentInfo)
    }

    @concurrent static func readAttachment(
        _ url: URL, kind: (type: String, mime: String)
    ) async -> Result<NativeAgentShared.MultimodalAttachment, AttachmentRefusal> {
        guard let data = try? readAttachmentFile(url) else {
            return .failure(.init(message: "Couldn't read file: \(url.lastPathComponent)"))
        }
        guard data.count <= fileByteLimit else {
            return .failure(.init(message: "File too large (limit: 10 MB): \(url.lastPathComponent)"))
        }
        return .success(NativeAgentShared.MultimodalAttachment(
            type: kind.type,
            base64: data.base64EncodedString(),
            mime: kind.mime,
            name: url.lastPathComponent,
            byteSize: data.count
        ))
    }
}
