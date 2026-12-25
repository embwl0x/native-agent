import Foundation
// Blueprint: | `MadeFile.swift` | One version of a thing the agent made, asked for by the phone and carried from the Mac part by part: which piece, which part, what the file is called and how many parts it has |

public struct MadeFileRequest: Codable, Hashable, Sendable {
    public static let action = "madeFile"

    public let ref: String
    public let version: Int?
    public let part: Int
    public let revision: String?

    public init(ref: String, version: Int?, part: Int, revision: String? = nil) {
        self.ref = ref
        self.version = version
        self.part = part
        self.revision = revision
    }
}

public struct MadeFilePart: Codable, Equatable, Sendable {
    public static let partBytes = 192 * 1024
    public static let sizeLimit = 24 * 1024 * 1024

    public let name: String
    public let type: String
    public let version: Int?
    public let revision: String
    public let size: Int
    public let part: Int
    public let parts: Int
    public let bytes: String

    public init(name: String, type: String, version: Int?, revision: String, size: Int, part: Int, parts: Int, bytes: Data) {
        self.name = name
        self.type = type
        self.version = version
        self.revision = revision
        self.size = size
        self.part = part
        self.parts = parts
        self.bytes = bytes.base64URLEncodedString()
    }

    public var data: Data? {
        var text = bytes.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text)
    }
}
