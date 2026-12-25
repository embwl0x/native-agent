import Foundation
// Blueprint: | `ChatAttachmentTypeResolver.swift` | Chat file types, the kept kind of any other file, picture types by pasteboard identifier and byte limits |

public enum ChatAttachmentTypeResolver {
    public static let fileByteLimit = 10_000_000
    public static let folderMIME = "inode/directory"
    public static let kept = (type: "file", mime: "application/octet-stream")

    public static func anyTypeAndMime(forExtension ext: String) -> (type: String, mime: String) {
        switch ext.lowercased() {
        case "tif", "tiff": ("image", "image/tiff")
        case "heif": ("image", "image/heif")
        case "bmp": ("image", "image/bmp")
        case "docx": ("file", "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
        case "csv": ("file", "text/csv")
        default: typeAndMime(forExtension: ext) ?? kept
        }
    }

    public static func imageType(in identifiers: [String]) -> String? {
        identifiers.first { imageMIME($0) != nil }
    }

    public static func imageMIME(_ identifier: String) -> String? {
        switch identifier {
        case "public.png": "image/png"
        case "public.jpeg": "image/jpeg"
        case "public.tiff": "image/tiff"
        case "public.heic": "image/heic"
        case "com.compuserve.gif": "image/gif"
        case "org.webmproject.webp": "image/webp"
        default: nil
        }
    }

    public static func typeAndMime(forExtension ext: String) -> (type: String, mime: String)? {
        switch ext.lowercased() {
        case "png":
            return ("image", "image/png")
        case "jpg", "jpeg":
            return ("image", "image/jpeg")
        case "heic":
            return ("image", "image/heic")
        case "webp":
            return ("image", "image/webp")
        case "gif":
            return ("image", "image/gif")
        case "pdf":
            return ("file", "application/pdf")
        case "txt", "md":
            return ("file", "text/plain")
        default:
            return nil
        }
    }
}
