import Foundation
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `MadeThing.swift` | One thing the agent made or sent, as the phone names it: a file on a message or a piece of Make, what it is called and its kind; how the phone draws it once the file is here, and as what the user holds when they point at it |

struct MadeThing: Codable, Hashable, Sendable {
    enum Drawing: Sendable { case picture, movie, page, words(String), board, quickLook }

    enum Subject: Codable, Hashable, Sendable {
        case attachment(conversation: String, message: String, id: String)
        case piece(ref: String, version: Int?)
    }

    let subject: Subject
    var name: String
    var type: String
    var made: MadeVersion?
    var returning: InHand.Spot?

    private enum CodingKeys: CodingKey { case subject, name, type, made }

    struct Mark: Hashable {
        let pairing: String
        let subject: Subject
        let rendition: InHand.Rendition
    }

    init(subject: Subject, name: String, type: String) {
        self.subject = subject
        self.name = name
        self.type = type
    }

    init(conversation: String, message: String, attachment: ChatAttachmentSummary) {
        let message = attachment.holder ?? message
        let type = attachment.mime.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
            ?? (attachment.name as NSString).pathExtension.lowercased()
        self.init(subject: .attachment(conversation: conversation, message: message, id: attachment.id), name: attachment.name, type: type)
        made = attachment.made
    }

    func held(_ file: URL, version: Int?) -> InHand? {
        let kind: InHand.Kind = if case .picture = Self.drawing(file) { .picture } else { .file }
        switch subject {
        case .piece(let ref, let asked):
            return (version ?? asked).map { .made(ref, version: String($0), line: file.deletingPathExtension().lastPathComponent, kind: kind) }
        case .attachment(let conversation, let message, let id):
            var held = InHand(kind, line: title, message: message, start: .init(block: id), session: conversation)
            held.made = made
            held.attachment = id
            return held
        }
    }

    var title: String {
        let words = (name as NSString).deletingPathExtension
        return ["", "attachment"].contains(words) || Int(words) != nil ? kindWord : words
    }

    var symbol: String {
        guard let kind = UTType(filenameExtension: type) else { return "doc" }
        return kind.conforms(to: .image) ? "photo" : kind.conforms(to: .html) ? "macwindow" : kind.conforms(to: .spreadsheet)
            || kind.conforms(to: .commaSeparatedText) ? "tablecells" : kind.conforms(to: .audiovisualContent) ? "play.rectangle"
            : kind.conforms(to: .presentation) ? "rectangle.on.rectangle" : "doc.text"
    }

    private var kindWord: String {
        guard let kind = UTType(filenameExtension: type) else { return "File" }
        return kind.conforms(to: .image) ? "Picture" : kind.conforms(to: .html) ? "Page" : kind.conforms(to: .spreadsheet) ? "Sheet" : "Document"
    }

    static func fileName(_ name: String, type: String) -> String {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
        let plain = safe.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).trimmedNonEmpty ?? "File"
        let named = (plain as NSString).pathExtension.lowercased()
        guard !type.isEmpty, named != type.lowercased(), !(named == "jpeg" && type == "jpg") else { return plain }
        let known = UTType(filenameExtension: named).map { !$0.isDynamic } ?? false
        return (known ? (plain as NSString).deletingPathExtension : plain) + "." + type
    }

    static func drawing(_ file: URL) -> Drawing {
        switch file.pathExtension.lowercased() {
        case "html", "htm", "svg": .page
        case "md", "markdown": .words("markdown")
        case "txt": .words("plain")
        case let type where BoardDocument.isBoard(type: type): .board
        case "gif": .quickLook
        case let type where ThingShape.Kind(type: type) == .picture: .picture
        case let type where ThingShape.Kind(type: type) == .movie: .movie
        default: .quickLook
        }
    }
}
