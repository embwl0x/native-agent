import Foundation
// Blueprint: | `WindowPicture.swift` | `WindowPicture`: where the window keeps the last picture it held and the words the user has not sent, one file a conversation, a page or a place under the data root, and how the picture goes: a conversation's with it, or the whole of it when the agent's setup is reset, the user's words staying |

public struct WindowPicture: Sendable {
    public static let folder = "window_picture"
    public static let wordsFolder = "window_words"

    public let shell: URL
    public let conversations: URL
    public let pages: URL
    public let words: URL

    public init(dataRoot: URL) {
        let picture = dataRoot.appendingPathComponent(Self.folder, isDirectory: true)
        shell = picture.appendingPathComponent("shell.json")
        conversations = picture.appendingPathComponent("conversations", isDirectory: true)
        pages = picture.appendingPathComponent("pages", isDirectory: true)
        words = dataRoot.appendingPathComponent(Self.wordsFolder, isDirectory: true)
    }

    public static func name(_ id: String) -> String { StableHash.sha256UUID(utf8: id).uuidString }

    public func conversation(_ session: String) -> URL { conversations.appendingPathComponent(Self.name(session) + ".json") }
    public func page(_ page: String) -> URL { pages.appendingPathComponent(Self.name(page) + ".json") }
    public func words(in place: String) -> URL { words.appendingPathComponent(Self.name(place), isDirectory: true) }

    public static func forgetConversation(_ session: String, dataRoot: URL) throws {
        try remove(WindowPicture(dataRoot: dataRoot).conversation(session))
    }

    public static func forgetPicture(dataRoot: URL) throws {
        try remove(dataRoot.appendingPathComponent(folder, isDirectory: true))
    }

    public static func remove(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }
}
